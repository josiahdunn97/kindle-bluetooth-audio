"""Regression tests for the pinned Bumble 0.0.226 integration."""
import unittest

from bumble.a2dp import make_audio_source_service_sdp_records
from bumble.device import Device, DeviceConfiguration


class BumbleIntegrationTests(unittest.TestCase):
    def test_classic_controller_options_are_set_before_device_creation(self):
        config = DeviceConfiguration(
            name="Kindle Audio",
            classic_enabled=True,
            le_enabled=False,
            connectable=True,
            discoverable=True,
        )
        device = Device(config=config)
        self.assertTrue(device.classic_enabled)
        self.assertFalse(device.le_enabled)
        self.assertTrue(device.connectable)
        self.assertTrue(device.discoverable)

    def test_a2dp_source_record_uses_bumble_sdp_registry(self):
        device = Device(config=DeviceConfiguration(classic_enabled=True, le_enabled=False))
        handle = 0x00010001
        records = make_audio_source_service_sdp_records(handle)
        device.sdp_server.service_records[handle] = records
        self.assertIs(device.sdp_server.service_records[handle], records)
        self.assertGreaterEqual(len(records), 5)


if __name__ == "__main__":
    unittest.main()
