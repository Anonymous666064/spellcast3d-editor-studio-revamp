"""SeedVR2 on one picture at a time, as Omni-Texture's detail pass runs it (detail_worker.py): what its runner
computes for a video of a single frame, without the work a video needs.

- The VAE's convolutions are causal 3D ones: a single frame is repeated in time before each, so every step of the
  kernel in time sees the same picture, and the layer is a 2D convolution with those steps summed. Vae2d is the VAE
  as that 2D network (a third of the arithmetic, no frames copied): the same picture within rounding.
- The DiT's file holds 8-bit floats, which the runner casts to the precision it computes in at every call - as long
  as the matrix products themselves. The blocks that stay on the card are cast once (cast_resident).
- After every picture the runner moves the DiT to RAM, and back for the next. It stays where it is.

`install` puts these into the runner's classes; its own flow, tiles and blending stay as they are.
"""

from __future__ import annotations

from typing import Any

import torch
import torch.nn as nn
import torch.nn.functional as F

GROUPS, EPS = 32, 1e-6
WIDTHS = (128, 256, 512, 512)      # the channels of the encoder's four levels (the decoder's, reversed)
LATENT = 16                        # the latent's channels (the encoder makes twice as many: mean and log-variance)


def _norm(channels: int) -> nn.GroupNorm:
    return nn.GroupNorm(GROUPS, channels, eps=EPS)


class _Res(nn.Module):
    def __init__(self, cin: int, cout: int) -> None:
        super().__init__()
        self.norm1, self.conv1 = _norm(cin), nn.Conv2d(cin, cout, 3, padding=1)
        self.norm2, self.conv2 = _norm(cout), nn.Conv2d(cout, cout, 3, padding=1)
        self.conv_shortcut = nn.Conv2d(cin, cout, 1) if cin != cout else None

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        h = self.conv1(F.silu(self.norm1(x)))
        h = self.conv2(F.silu(self.norm2(h)))
        return (x if self.conv_shortcut is None else self.conv_shortcut(x)) + h


class _Attention(nn.Module):
    """The middle block's attention: one head over the picture's places."""

    def __init__(self, channels: int) -> None:
        super().__init__()
        self.group_norm = _norm(channels)
        self.to_q, self.to_k, self.to_v = (nn.Linear(channels, channels) for _ in range(3))
        self.to_out = nn.ModuleList([nn.Linear(channels, channels)])

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        b, c, h, w = x.shape
        y = self.group_norm(x).reshape(b, c, h * w).transpose(1, 2)
        y = F.scaled_dot_product_attention(self.to_q(y)[:, None], self.to_k(y)[:, None], self.to_v(y)[:, None])[:, 0]
        return x + self.to_out[0](y).transpose(1, 2).reshape(b, c, h, w)


class _Mid(nn.Module):
    def __init__(self, channels: int) -> None:
        super().__init__()
        self.resnets = nn.ModuleList([_Res(channels, channels), _Res(channels, channels)])
        self.attentions = nn.ModuleList([_Attention(channels)])

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        return self.resnets[1](self.attentions[0](self.resnets[0](x)))


class _Down(nn.Module):
    def __init__(self, cin: int, cout: int, last: bool) -> None:
        super().__init__()
        self.resnets = nn.ModuleList([_Res(cin, cout), _Res(cout, cout)])
        self.downsamplers = None if last else nn.ModuleList([nn.ModuleDict({"conv": nn.Conv2d(cout, cout, 3, stride=2)})])

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        for res in self.resnets:
            x = res(x)
        if self.downsamplers is not None:
            x = self.downsamplers[0]["conv"](F.pad(x, (0, 1, 0, 1)))
        return x


class _Up(nn.Module):
    def __init__(self, cin: int, cout: int, last: bool) -> None:
        super().__init__()
        self.resnets = nn.ModuleList([_Res(cin if i == 0 else cout, cout) for i in range(3)])
        self.upsamplers = None if last else nn.ModuleList([nn.ModuleDict({
            "upscale_conv": nn.Conv2d(cout, cout * 4, 1), "conv": nn.Conv2d(cout, cout, 3, padding=1)})])

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        for res in self.resnets:
            x = res(x)
        if self.upsamplers is not None:
            up = self.upsamplers[0]
            x = up["conv"](F.pixel_shuffle(up["upscale_conv"](x), 2))
        return x


class _Encoder(nn.Module):
    def __init__(self) -> None:
        super().__init__()
        self.conv_in = nn.Conv2d(3, WIDTHS[0], 3, padding=1)
        self.down_blocks = nn.ModuleList(_Down(WIDTHS[max(0, i - 1)], WIDTHS[i], i == len(WIDTHS) - 1)
                                         for i in range(len(WIDTHS)))
        self.mid_block = _Mid(WIDTHS[-1])
        self.conv_norm_out, self.conv_out = _norm(WIDTHS[-1]), nn.Conv2d(WIDTHS[-1], 2 * LATENT, 3, padding=1)

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        x = self.conv_in(x)
        for block in self.down_blocks:
            x = block(x)
        return self.conv_out(F.silu(self.conv_norm_out(self.mid_block(x))))


class _Decoder(nn.Module):
    def __init__(self) -> None:
        super().__init__()
        widths = WIDTHS[::-1]
        self.conv_in = nn.Conv2d(LATENT, widths[0], 3, padding=1)
        self.mid_block = _Mid(widths[0])
        self.up_blocks = nn.ModuleList(_Up(widths[max(0, i - 1)], widths[i], i == len(widths) - 1)
                                       for i in range(len(widths)))
        self.conv_norm_out, self.conv_out = _norm(widths[-1]), nn.Conv2d(widths[-1], 3, 3, padding=1)

    def forward(self, z: torch.Tensor) -> torch.Tensor:
        x = self.mid_block(self.conv_in(z))
        for block in self.up_blocks:
            x = block(x)
        return self.conv_out(F.silu(self.conv_norm_out(x)))


def folded(state: dict[str, torch.Tensor]) -> dict[str, torch.Tensor]:
    """The 3D VAE's layers (its state_dict) as the 2D network computes them for a single frame."""
    named = {}
    for name, tensor in state.items():
        if name.split(".")[0] not in ("encoder", "decoder"):
            continue
        # A causal convolution: the kernel's steps in time all see the one frame.
        named[name] = tensor.float().sum(2) if tensor.ndim == 5 else tensor.float()
    for name in [n for n in named if n.endswith(".upscale_conv.weight")]:
        # The 3D layer makes each channel (x y z c) times over, laid out as b c (f z) (h x) (w y), and of the steps
        # in time z the first alone is kept; pixel_shuffle wants (c x y).
        made, channels = named[name].shape[:2]
        steps = made // (4 * channels)
        kept = torch.arange(made).reshape(2, 2, steps, channels)[:, :, 0].permute(2, 0, 1).reshape(-1)
        for kind in ("weight", "bias"):
            layer = name.removesuffix("weight") + kind
            named[layer] = named[layer][kept]
    return named


class Vae2d(nn.Module):
    """SeedVR2's VAE for one frame: encode(b 3 h w) -> b 32 h/8 w/8, decode(b 16 h w) -> b 3 8h 8w."""

    def __init__(self) -> None:
        super().__init__()
        self.encoder, self.decoder = _Encoder(), _Decoder()

    @classmethod
    def of(cls, state: dict[str, torch.Tensor]) -> "Vae2d":
        net = cls()
        net.load_state_dict(folded(state), strict=True)
        return net.eval()


def _single_frames_in_2d(vae_class: Any) -> None:
    """The runner's VAE takes a single frame (b c 1 h w: a tile of it, or all of it) through Vae2d from now on."""
    encode_3d, decode_3d = vae_class._encode, vae_class._decode

    def flat(vae: Any, like: torch.Tensor) -> Vae2d:
        net = getattr(vae, "_flat", None)
        if net is None or next(net.parameters()).device != like.device:
            dtype = next(vae.parameters()).dtype
            net = vae._flat = Vae2d.of(vae.state_dict()).to(like.device, dtype)
        return net

    def _encode(self, x: torch.Tensor, *args: Any, **kwargs: Any) -> torch.Tensor:
        if x.ndim != 5 or x.shape[2] != 1:
            return encode_3d(self, x, *args, **kwargs)
        return flat(self, x).encoder(x[:, :, 0])[:, :, None]

    def _decode(self, z: torch.Tensor, *args: Any, **kwargs: Any) -> torch.Tensor:
        if z.ndim != 5 or z.shape[2] != 1:
            return decode_3d(self, z, *args, **kwargs)
        return flat(self, z).decoder(z[:, :, 0])[:, :, None]

    vae_class._encode, vae_class._decode = _encode, _decode


def cast_resident(dit: Any, dtype: torch.dtype) -> None:
    """The DiT's blocks that stay on the card (the runner swaps the first `blocks_to_swap` in and out), in the
    precision it computes in - once, where the runner would cast each at every call."""
    model = getattr(dit, "dit_model", dit)
    if getattr(model, "_resident_cast", None) == dtype:
        return
    swapped = getattr(model, "blocks_to_swap", -1)           # (the last swapped block's index)
    for index, block in enumerate(model.blocks):
        if index > swapped:
            block.to(dtype=dtype)
    model._resident_cast = dtype


def _resident_blocks_cast_once(infer_class: Any) -> None:
    sample = infer_class.inference

    def inference(self, *args: Any, **kwargs: Any) -> Any:
        if torch.is_autocast_enabled():                      # (the runner computes under autocast when the file's
            cast_resident(self.dit, torch.get_autocast_gpu_dtype())    # precision is not the one it computes in)
        return sample(self, *args, **kwargs)

    infer_class.inference = inference


def _dit_stays_between_pictures(phases: Any) -> None:
    """A DiT the runner keeps for the next picture (cache_model) is left on the card, its blocks where they are."""
    cleanup = phases.cleanup_dit

    def cleanup_dit(runner: Any, debug: Any = None, cache_model: bool = False) -> None:
        if not cache_model:
            cleanup(runner, debug=debug, cache_model=cache_model)

    phases.cleanup_dit = cleanup_dit


def install(vae_class: Any, infer_class: Any, phases: Any) -> None:
    """Into the runner's VAE class (VideoAutoencoderKL), its inference class (VideoDiffusionInfer) and the module
    of its phases (generation_phases)."""
    if getattr(vae_class, "_single_frames_in_2d", False):
        return
    _single_frames_in_2d(vae_class)
    _resident_blocks_cast_once(infer_class)
    _dit_stays_between_pictures(phases)
    vae_class._single_frames_in_2d = True
