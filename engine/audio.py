"""A2DP SBC configuration, encoder, and RTP framing primitives.

This module is independent of KOReader and does not open the Bluetooth device.
All SBC settings are selected from the remote endpoint's AVDTP capabilities.
"""
from __future__ import annotations

import ctypes
import ctypes.util
import os
from dataclasses import dataclass
from typing import Iterable, Optional

from bumble.a2dp import A2DP_SBC_CODEC_TYPE, SbcMediaCodecInformation
from bumble.avdtp import (
    AVDTP_MEDIA_CODEC_SERVICE_CATEGORY,
    MediaCodecCapabilities,
)
from bumble.rtp import MediaPacket


@dataclass(frozen=True)
class NegotiatedSbc:
    sample_rate: int
    channel_mode: int
    blocks: int
    subbands: int
    allocation: int
    minimum_bitpool: int
    maximum_bitpool: int

    @property
    def channels(self) -> int:
        return 1 if self.channel_mode == 0 else 2

    @property
    def samples_per_frame(self) -> int:
        return self.blocks * self.subbands

    def as_bumble_codec(self) -> SbcMediaCodecInformation:
        info = SbcMediaCodecInformation
        return info(
            info.SamplingFrequency.from_int(self.sample_rate),
            info.ChannelMode(self.channel_mode),
            info.BlockLength({4: info.BlockLength.BL_4,
                              8: info.BlockLength.BL_8,
                              12: info.BlockLength.BL_12,
                              16: info.BlockLength.BL_16}[self.blocks]),
            info.Subbands({4: info.Subbands.S_4, 8: info.Subbands.S_8}[self.subbands]),
            info.AllocationMethod({0: info.AllocationMethod.LOUDNESS,
                                   1: info.AllocationMethod.SNR}[self.allocation]),
            self.minimum_bitpool,
            self.maximum_bitpool,
        )

    def libsbc_values(self) -> dict[str, int]:
        # BlueZ libsbc public sbc_t enum values.
        return {
            "frequency": {16000: 0, 32000: 1, 44100: 2, 48000: 3}[self.sample_rate],
            "blocks": {4: 0, 8: 1, 12: 2, 16: 3}[self.blocks],
            "subbands": {4: 0, 8: 1}[self.subbands],
            "mode": {
                int(SbcMediaCodecInformation.ChannelMode.MONO): 0,
                int(SbcMediaCodecInformation.ChannelMode.DUAL_CHANNEL): 1,
                int(SbcMediaCodecInformation.ChannelMode.STEREO): 2,
                int(SbcMediaCodecInformation.ChannelMode.JOINT_STEREO): 3,
            }[self.channel_mode],
            "allocation": self.allocation,
            "bitpool": self.maximum_bitpool,
        }


def resolve_sbc_library(explicit: Optional[str] = None) -> str:
    """Resolve libsbc from an explicit path, environment, system, or known device path."""
    if explicit:
        return explicit
    configured = os.environ.get("BTA_LIBSBC")
    if configured:
        return configured
    discovered = ctypes.util.find_library("sbc")
    if discovered:
        return discovered
    bundled = os.path.abspath(
        os.path.join(os.path.dirname(__file__), "..", "lib", "libsbc.so.1")
    )
    for candidate in (
        bundled,
        "/mnt/us/btaudio/lib/libsbc.so.1",
        "/mnt/us/tmp/libsbc.so.1",
    ):
        if os.path.isfile(candidate):
            return candidate
    return "libsbc.so.1"


def _first_common(mask, ordered: Iterable):
    for value in ordered:
        if mask & value:
            return value
    return None


SBC_PROFILES = {
    "A": {"sample_rate": 44100, "channel_mode": "JOINT_STEREO", "bitpool": 45},
    "B": {"sample_rate": 48000, "channel_mode": "JOINT_STEREO", "bitpool": 45},
    "C": {"sample_rate": 44100, "channel_mode": "STEREO", "bitpool": 45},
}


def negotiate_sbc(remote_capabilities: Iterable, profile: str = "default") -> NegotiatedSbc:
    """Choose a peer-supported SBC configuration, optionally forcing a test profile."""
    profile = str(profile).upper() if str(profile).lower() != "default" else "default"
    if profile != "default" and profile not in SBC_PROFILES:
        raise ValueError(f"unknown SBC profile {profile!r}; use default, A, B, or C")
    codec = None
    for capability in remote_capabilities:
        if getattr(capability, "service_category", None) != AVDTP_MEDIA_CODEC_SERVICE_CATEGORY:
            continue
        if getattr(capability, "media_codec_type", None) == A2DP_SBC_CODEC_TYPE:
            codec = capability.media_codec_information
            break
    if codec is None or not isinstance(codec, SbcMediaCodecInformation):
        raise ValueError("remote endpoint does not advertise SBC")

    info = SbcMediaCodecInformation
    if profile == "default":
        frequency = _first_common(
            codec.sampling_frequency,
            [info.SamplingFrequency.SF_44100, info.SamplingFrequency.SF_48000,
             info.SamplingFrequency.SF_32000, info.SamplingFrequency.SF_16000],
        )
        channel = _first_common(
            codec.channel_mode,
            [info.ChannelMode.JOINT_STEREO, info.ChannelMode.STEREO,
             info.ChannelMode.DUAL_CHANNEL, info.ChannelMode.MONO],
        )
        target_bitpool = 53
    else:
        requested = SBC_PROFILES[profile]
        frequency = {
            44100: info.SamplingFrequency.SF_44100,
            48000: info.SamplingFrequency.SF_48000,
        }[requested["sample_rate"]]
        channel = getattr(info.ChannelMode, requested["channel_mode"])
        if not (codec.sampling_frequency & frequency):
            raise ValueError(f"SBC profile {profile} requires {requested['sample_rate']} Hz, not advertised by peer")
        if not (codec.channel_mode & channel):
            raise ValueError(f"SBC profile {profile} requires {requested['channel_mode']}, not advertised by peer")
        target_bitpool = requested["bitpool"]
    blocks = _first_common(
        codec.block_length,
        [info.BlockLength.BL_16, info.BlockLength.BL_12,
         info.BlockLength.BL_8, info.BlockLength.BL_4],
    )
    subbands = _first_common(codec.subbands, [info.Subbands.S_8, info.Subbands.S_4])
    allocation = _first_common(
        codec.allocation_method,
        [info.AllocationMethod.LOUDNESS, info.AllocationMethod.SNR],
    )
    if None in (frequency, channel, blocks, subbands, allocation):
        raise ValueError("remote SBC capabilities have no usable intersection")

    min_bitpool = max(2, int(codec.minimum_bitpool_value))
    max_bitpool = min(target_bitpool, 53, int(codec.maximum_bitpool_value))
    if min_bitpool > max_bitpool:
        raise ValueError("remote SBC bitpool range is invalid")

    rate = {
        info.SamplingFrequency.SF_16000: 16000,
        info.SamplingFrequency.SF_32000: 32000,
        info.SamplingFrequency.SF_44100: 44100,
        info.SamplingFrequency.SF_48000: 48000,
    }[frequency]
    block_count = {
        info.BlockLength.BL_4: 4, info.BlockLength.BL_8: 8,
        info.BlockLength.BL_12: 12, info.BlockLength.BL_16: 16,
    }[blocks]
    subband_count = {info.Subbands.S_4: 4, info.Subbands.S_8: 8}[subbands]
    allocation_value = 0 if allocation == info.AllocationMethod.LOUDNESS else 1

    return NegotiatedSbc(
        sample_rate=rate,
        channel_mode=int(channel),
        blocks=block_count,
        subbands=subband_count,
        allocation=allocation_value,
        minimum_bitpool=min_bitpool,
        maximum_bitpool=max_bitpool,
    )


def make_local_sbc_capabilities() -> MediaCodecCapabilities:
    """Advertise standard SBC source capabilities supported by libsbc."""
    info = SbcMediaCodecInformation
    codec = info(
        info.SamplingFrequency.SF_44100 | info.SamplingFrequency.SF_48000
        | info.SamplingFrequency.SF_32000 | info.SamplingFrequency.SF_16000,
        info.ChannelMode.MONO | info.ChannelMode.DUAL_CHANNEL
        | info.ChannelMode.STEREO | info.ChannelMode.JOINT_STEREO,
        info.BlockLength.BL_4 | info.BlockLength.BL_8
        | info.BlockLength.BL_12 | info.BlockLength.BL_16,
        info.Subbands.S_4 | info.Subbands.S_8,
        info.AllocationMethod.SNR | info.AllocationMethod.LOUDNESS,
        2, 53,
    )
    return MediaCodecCapabilities(
        media_type=0,
        media_codec_type=A2DP_SBC_CODEC_TYPE,
        media_codec_information=codec,
    )


class _SbcStruct(ctypes.Structure):
    _fields_ = [
        ("flags", ctypes.c_ulong),
        ("frequency", ctypes.c_uint8),
        ("blocks", ctypes.c_uint8),
        ("subbands", ctypes.c_uint8),
        ("mode", ctypes.c_uint8),
        ("allocation", ctypes.c_uint8),
        ("bitpool", ctypes.c_uint8),
        ("endian", ctypes.c_uint8),
    ]


class SbcEncoder:
    """Thin BlueZ libsbc wrapper configured from the negotiated AVDTP result."""

    def __init__(self, config: NegotiatedSbc, library: Optional[str] = None):
        name = resolve_sbc_library(library)
        self.lib = ctypes.CDLL(name)
        self.state = ctypes.create_string_buffer(1024)
        self.lib.sbc_init.argtypes = [ctypes.c_void_p, ctypes.c_ulong]
        self.lib.sbc_init.restype = ctypes.c_int
        self.lib.sbc_encode.argtypes = [
            ctypes.c_void_p, ctypes.c_void_p, ctypes.c_size_t,
            ctypes.c_void_p, ctypes.c_size_t, ctypes.POINTER(ctypes.c_ssize_t),
        ]
        self.lib.sbc_encode.restype = ctypes.c_ssize_t
        self.lib.sbc_get_codesize.argtypes = [ctypes.c_void_p]
        self.lib.sbc_get_codesize.restype = ctypes.c_int
        self.lib.sbc_get_frame_length.argtypes = [ctypes.c_void_p]
        self.lib.sbc_get_frame_length.restype = ctypes.c_int
        self.lib.sbc_finish.argtypes = [ctypes.c_void_p]
        self.lib.sbc_finish.restype = None

        if self.lib.sbc_init(self.state, 0) != 0:
            raise RuntimeError("sbc_init failed")
        values = config.libsbc_values()
        native = ctypes.cast(self.state, ctypes.POINTER(_SbcStruct)).contents
        native.frequency = values["frequency"]
        native.blocks = values["blocks"]
        native.subbands = values["subbands"]
        native.mode = values["mode"]
        native.allocation = values["allocation"]
        native.bitpool = values["bitpool"]
        native.endian = 0  # little-endian PCM
        self.config = config
        self.closed = False
        self.codesize = int(self.lib.sbc_get_codesize(self.state))
        self.frame_length = int(self.lib.sbc_get_frame_length(self.state))
        if self.codesize <= 0 or self.frame_length <= 0:
            self.close()
            raise RuntimeError("libsbc rejected negotiated configuration")
        self.closed = False

    def encode(self, pcm: bytes) -> bytes:
        if self.closed:
            raise RuntimeError("SBC encoder is closed")
        if len(pcm) != self.codesize:
            raise ValueError(f"expected {self.codesize} PCM bytes, got {len(pcm)}")
        src = ctypes.create_string_buffer(pcm)
        dst = ctypes.create_string_buffer(self.frame_length + 32)
        written = ctypes.c_ssize_t(0)
        result = self.lib.sbc_encode(
            self.state, src, len(pcm), dst, len(dst), ctypes.byref(written)
        )
        if result < 0 or written.value <= 0:
            raise RuntimeError(f"sbc_encode failed ({result})")
        return dst.raw[:written.value]

    def close(self):
        if not getattr(self, "closed", True):
            self.lib.sbc_finish(self.state)
            self.closed = True


class SbcRtpPacketizer:
    """Pack encoded SBC frames into RTP payloads within the negotiated L2CAP MTU."""

    def __init__(self, encoder: SbcEncoder, peer_mtu: int):
        self.encoder = encoder
        self.peer_mtu = int(peer_mtu)
        # 12-byte RTP header and 1-byte SBC frame-count header.
        self.frames_per_packet = min(15, (self.peer_mtu - 13) // encoder.frame_length)
        if self.frames_per_packet < 1:
            raise ValueError("peer MTU is too small for one SBC frame")
        self.sequence = 0
        self.timestamp = 0

    def packet(self, pcm_frames: Iterable[bytes]) -> MediaPacket:
        encoded = [self.encoder.encode(frame) for frame in pcm_frames]
        if not encoded or len(encoded) > self.frames_per_packet:
            raise ValueError("invalid number of SBC frames for RTP packet")
        payload = bytes([len(encoded)]) + b"".join(encoded)
        packet = MediaPacket(
            version=2, padding=0, extension=0, marker=0,
            sequence_number=self.sequence, timestamp=self.timestamp,
            ssrc=0, csrc_list=[], payload_type=96, payload=payload,
        )
        packet.timestamp_seconds = self.timestamp / self.encoder.config.sample_rate
        self.sequence = (self.sequence + 1) & 0xFFFF
        self.timestamp = (
            self.timestamp + self.encoder.config.samples_per_frame * len(encoded)
        ) & 0xFFFFFFFF
        return packet
