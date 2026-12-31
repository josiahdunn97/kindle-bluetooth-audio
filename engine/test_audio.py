import unittest

from bumble.a2dp import SbcMediaCodecInformation
from bumble.avdtp import MediaCodecCapabilities, AVDTP_MEDIA_CODEC_SERVICE_CATEGORY

from audio import (
    NegotiatedSbc, negotiate_sbc, make_local_sbc_capabilities, SbcRtpPacketizer, SbcEncoder,
)


def peer_caps():
    info = SbcMediaCodecInformation
    codec = info(
        info.SamplingFrequency.SF_44100 | info.SamplingFrequency.SF_48000,
        info.ChannelMode.JOINT_STEREO | info.ChannelMode.STEREO,
        info.BlockLength.BL_16 | info.BlockLength.BL_8,
        info.Subbands.S_8,
        info.AllocationMethod.LOUDNESS,
        12, 45,
    )
    return [MediaCodecCapabilities(
        media_type=0, media_codec_type=0, media_codec_information=codec
    )]


class NegotiationTests(unittest.TestCase):
    def test_selects_only_values_advertised_by_peer(self):
        config = negotiate_sbc(peer_caps())
        self.assertEqual(config.sample_rate, 44100)
        self.assertEqual(config.channel_mode, int(SbcMediaCodecInformation.ChannelMode.JOINT_STEREO))
        self.assertEqual(config.blocks, 16)
        self.assertEqual(config.subbands, 8)
        self.assertEqual(config.minimum_bitpool, 12)
        self.assertEqual(config.maximum_bitpool, 45)
        selected = config.as_bumble_codec()
        self.assertEqual(int(selected.sampling_frequency), int(SbcMediaCodecInformation.SamplingFrequency.SF_44100))
        self.assertEqual(int(selected.channel_mode), int(SbcMediaCodecInformation.ChannelMode.JOINT_STEREO))

    def test_sbc_experiment_profiles(self):
        info = SbcMediaCodecInformation
        expected = {
            "A": (44100, info.ChannelMode.JOINT_STEREO),
            "B": (48000, info.ChannelMode.JOINT_STEREO),
            "C": (44100, info.ChannelMode.STEREO),
        }
        for name, (rate, mode) in expected.items():
            with self.subTest(profile=name):
                config = negotiate_sbc(peer_caps(), name)
                self.assertEqual(config.sample_rate, rate)
                self.assertEqual(config.channel_mode, int(mode))
                self.assertEqual(config.maximum_bitpool, 45)

    def test_profile_rejects_unadvertised_mode(self):
        info = SbcMediaCodecInformation
        codec = info(info.SamplingFrequency.SF_44100,
                     info.ChannelMode.JOINT_STEREO, info.BlockLength.BL_16,
                     info.Subbands.S_8, info.AllocationMethod.LOUDNESS, 12, 53)
        caps = [MediaCodecCapabilities(media_type=0, media_codec_type=0,
                                       media_codec_information=codec)]
        with self.assertRaisesRegex(ValueError, "not advertised"):
            negotiate_sbc(caps, "B")

    def test_local_capabilities_are_valid_sbc(self):
        caps = make_local_sbc_capabilities()
        self.assertEqual(caps.service_category, AVDTP_MEDIA_CODEC_SERVICE_CATEGORY)
        self.assertEqual(caps.media_codec_type, 0)

    def test_libsbc_encoder_and_rtp_packetizer(self):
        config = negotiate_sbc(peer_caps())
        encoder = SbcEncoder(config)
        try:
            silence = bytes(encoder.codesize)
            frame = encoder.encode(silence)
            self.assertEqual(len(frame), encoder.frame_length)
            packetizer = SbcRtpPacketizer(encoder, peer_mtu=672)
            frames = [silence] * packetizer.frames_per_packet
            packet = packetizer.packet(frames)
            self.assertEqual(packet.payload[0], packetizer.frames_per_packet)
            self.assertEqual(len(bytes(packet)), 12 + len(packet.payload))
        finally:
            encoder.close()

    def test_refuses_missing_sbc(self):
        with self.assertRaises(ValueError):
            negotiate_sbc([])

    def test_refuses_invalid_bitpool_range(self):
        info = SbcMediaCodecInformation
        codec = info(info.SamplingFrequency.SF_44100,
                     info.ChannelMode.JOINT_STEREO, info.BlockLength.BL_16,
                     info.Subbands.S_8, info.AllocationMethod.LOUDNESS, 54, 60)
        caps = [MediaCodecCapabilities(media_type=0, media_codec_type=0,
                                       media_codec_information=codec)]
        with self.assertRaises(ValueError):
            negotiate_sbc(caps)


if __name__ == "__main__":
    unittest.main()
