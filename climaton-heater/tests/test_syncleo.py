import contextlib
import asyncio
import io
import socket
import stat
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import AsyncMock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import syncleo


class ProtocolTests(unittest.TestCase):
    def test_frame_round_trip_and_rejects_malformed_length(self):
        frame = syncleo.build_frame(7, syncleo.FRAME_CMD, b"payload")
        self.assertEqual(syncleo.parse_frame(frame), (7, syncleo.FRAME_CMD, b"payload"))
        self.assertIsNone(syncleo.parse_frame(frame[:-1]))

    def test_encrypted_command_round_trip_with_peer_direction_keys(self):
        keys = syncleo.SessionKeys(bytes(range(16)), bytes(range(16, 32)))
        peer_keys = syncleo.SessionKeys(keys.tx_key_base, keys.tx_iv_base)
        frame = syncleo.encode_command(3, syncleo.CMD_MODE, b"\x02", keys)
        sequence, frame_type, encrypted = syncleo.parse_frame(frame)

        self.assertEqual(frame_type, syncleo.FRAME_CMD)
        self.assertEqual(
            syncleo.decode_command(sequence, encrypted, peer_keys),
            bytes((syncleo.CMD_MODE, 2)),
        )

    def test_x25519_session_key_derivation_returns_reversed_public_key(self):
        private_key = syncleo.x25519.X25519PrivateKey.generate()
        peer_private = syncleo.x25519.X25519PrivateKey.generate()
        peer_public = peer_private.public_key().public_bytes(
            syncleo.Encoding.Raw,
            syncleo.PublicFormat.Raw,
        )
        expected_public = private_key.public_key().public_bytes(
            syncleo.Encoding.Raw,
            syncleo.PublicFormat.Raw,
        )[::-1]

        public_key, keys = syncleo.derive_session_keys(
            peer_public[::-1].hex(),
            private_key=private_key,
        )

        self.assertEqual(public_key, expected_public)
        self.assertEqual(len(keys.tx_key_base), 16)
        self.assertEqual(len(keys.tx_iv_base), 16)

    def test_heater_temperature_and_mode_commands_are_bounded(self):
        self.assertEqual(syncleo.encode_temperature(24), b"\x18\x00")
        self.assertEqual(syncleo.encode_mode(4), 4)
        for invalid in (4, 36, 24.5, True, "24"):
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                syncleo.encode_temperature(invalid)
        for invalid in (-1, 5, True, "1"):
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                syncleo.encode_mode(invalid)

    def test_configuration_requires_ipv4_and_fixed_length_hex_credentials(self):
        config = syncleo.validate_config(
            {
                "host": "192.168.1.109",
                "port": "41122",
                "public_key": "ab" * 32,
                "token": "cd" * 16,
            }
        )
        self.assertEqual(config["port"], 41122)
        self.assertEqual(config["host"], "192.168.1.109")
        for changes in (
            {"host": "example.com"},
            {"host": "8.8.8.8"},
            {"public_key": "ab" * 31},
            {"token": "cd" * 15},
            {"port": 65536},
            {"port": 41122.5},
        ):
            request = {
                "host": "192.168.1.109",
                "port": 41122,
                "public_key": "ab" * 32,
                "token": "cd" * 16,
                **changes,
            }
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                syncleo.validate_config(request)

    def test_discovery_parser_extracts_only_local_type_46_heaters(self):
        output = "\n".join(
            (
                '+;wlan0;IPv4;1097bd08dbcc;_syncleo._udp;local',
                '=;wlan0;IPv6;1097bd08dbcc;_syncleo._udp;local;1097bd08dbcc.local;fe80::1;41122;"public=ab" "vendor=RusClimate" "basetype=46" "devtype=46" "protocol=3"',
                '=;wlan0;IPv4;1097bd08dbcc;_syncleo._udp;local;1097bd08dbcc.local;192.168.1.109;41122;"000000000000.temperature=20.50" "000000000000.target_temp=24.0" "public=3dfdf8385cb20b3fcb686f9361a61b580b263b0681b1327e138ca64cc2077344" "vendor=RusClimate" "basetype=46" "devtype=46" "firmware=1.37" "protocol=3"',
                '=;wlan0;IPv4;other;_syncleo._udp;local;other.local;192.168.1.110;41122;"public=ab" "vendor=Other" "basetype=46" "devtype=46" "protocol=3"',
            )
        )

        devices = syncleo.parse_discovery_output(output)

        self.assertEqual(len(devices), 1)
        self.assertEqual(devices[0]["host"], "192.168.1.109")
        self.assertEqual(devices[0]["port"], 41122)
        self.assertEqual(
            devices[0]["public_key"],
            "3dfdf8385cb20b3fcb686f9361a61b580b263b0681b1327e138ca64cc2077344",
        )
        self.assertEqual(devices[0]["current_temperature"], 20.5)
        self.assertEqual(devices[0]["target_temperature"], 24)

    def test_program_data_power_requires_index_zero_and_valid_level(self):
        self.assertEqual(syncleo.parse_heating_power_percent(b"\x00\x04"), 40)
        self.assertIsNone(syncleo.parse_heating_power_percent(b"\x01\x04"))
        self.assertIsNone(syncleo.parse_heating_power_percent(b"\x00\x0b"))
        self.assertIsNone(syncleo.parse_heating_power_percent(b"\x00"))


class LocalProtocolTests(unittest.IsolatedAsyncioTestCase):
    async def test_handshake_and_commands_with_loopback_device(self):
        loop = asyncio.get_running_loop()
        device_socket = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        device_socket.bind(("127.0.0.1", 0))
        device_socket.setblocking(False)

        device_private = syncleo.x25519.X25519PrivateKey.generate()
        device_public = device_private.public_key().public_bytes(
            syncleo.Encoding.Raw,
            syncleo.PublicFormat.Raw,
        )
        service = syncleo.HeaterService(Path(tempfile.gettempdir()) / "unused-heater-test")
        service.config = {
            "host": "127.0.0.1",
            "port": device_socket.getsockname()[1],
            "public_key": device_public[::-1].hex(),
            "token": "cd" * 16,
        }
        service.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        service.sock.setblocking(False)

        async def receive_handshake():
            packet, client = await asyncio.wait_for(
                loop.sock_recvfrom(device_socket, 2048),
                timeout=1,
            )
            sequence, frame_type, payload = syncleo.parse_frame(packet)
            self.assertEqual(sequence, 0)
            self.assertEqual(frame_type, syncleo.FRAME_CMD)
            self.assertEqual(payload[0], syncleo.CMD_HANDSHAKE)
            client_public = payload[1:33]
            _, device_keys = syncleo.derive_session_keys(
                client_public.hex(),
                private_key=device_private,
            )
            received_token = syncleo.aes_cbc_decrypt(
                device_keys.tx_key_base,
                device_keys.tx_iv_base,
                payload[33:],
                unpad=False,
            )
            peer_keys = syncleo.SessionKeys(
                device_keys.tx_key_base,
                device_keys.tx_iv_base,
            )
            await loop.sock_sendto(
                device_socket,
                syncleo.encode_ack(sequence, peer_keys),
                client,
            )
            return received_token, peer_keys

        handshake_task = asyncio.create_task(receive_handshake())
        output = io.StringIO()
        try:
            with contextlib.redirect_stdout(output):
                await service.handshake()
            received_token, peer_keys = await handshake_task
            self.assertEqual(received_token, bytes.fromhex("cd" * 16))
            self.assertTrue(service.connected)

            await service.send_command(
                syncleo.CMD_TARGET_TEMPERATURE,
                syncleo.encode_temperature(24),
            )
            command_packet, _ = await asyncio.wait_for(
                loop.sock_recvfrom(device_socket, 2048),
                timeout=1,
            )
            sequence, frame_type, encrypted = syncleo.parse_frame(command_packet)
            self.assertEqual(frame_type, syncleo.FRAME_CMD)
            self.assertEqual(
                syncleo.decode_command(sequence, encrypted, peer_keys),
                bytes((syncleo.CMD_TARGET_TEMPERATURE, 24, 0)),
            )

            with contextlib.redirect_stdout(output):
                await service.handle_request({"action": "set_mode", "mode": 2})
            speed_packet, _ = await asyncio.wait_for(
                loop.sock_recvfrom(device_socket, 2048),
                timeout=1,
            )
            mode_packet, _ = await asyncio.wait_for(
                loop.sock_recvfrom(device_socket, 2048),
                timeout=1,
            )
            speed_sequence, _, speed_payload = syncleo.parse_frame(speed_packet)
            mode_sequence, _, mode_payload = syncleo.parse_frame(mode_packet)
            self.assertEqual(
                syncleo.decode_command(speed_sequence, speed_payload, peer_keys),
                bytes((syncleo.CMD_SPEED, 1)),
            )
            self.assertEqual(
                syncleo.decode_command(mode_sequence, mode_payload, peer_keys),
                bytes((syncleo.CMD_MODE, 2)),
            )

            service.reset_connection()
            reconnect_task = asyncio.create_task(receive_handshake())
            with contextlib.redirect_stdout(output):
                await service.handle_request(
                    {"action": "set_temperature", "temperature": 26}
                )
            _, reconnected_peer_keys = await reconnect_task
            reconnect_packet, _ = await asyncio.wait_for(
                loop.sock_recvfrom(device_socket, 2048),
                timeout=1,
            )
            reconnect_sequence, _, reconnect_payload = syncleo.parse_frame(reconnect_packet)
            self.assertEqual(
                syncleo.decode_command(
                    reconnect_sequence,
                    reconnect_payload,
                    reconnected_peer_keys,
                ),
                bytes((syncleo.CMD_TARGET_TEMPERATURE, 26, 0)),
            )
            self.assertEqual(service.state["target_temperature"], 26)

            state_update = syncleo.encode_command(
                7,
                syncleo.CMD_CURRENT_TEMPERATURE,
                bytes((19, 60)),
                reconnected_peer_keys,
            )
            with contextlib.redirect_stdout(output):
                await service.handle_datagram(state_update)
            self.assertEqual(service.state["current_temperature"], 19.6)

            power_update = syncleo.encode_command(
                8,
                syncleo.CMD_PROGRAM_DATA,
                b"\x00\x05",
                reconnected_peer_keys,
            )
            with contextlib.redirect_stdout(output):
                await service.handle_datagram(power_update)
            self.assertEqual(service.state["heating_power_percent"], 50)
        finally:
            service.reset_connection()
            device_socket.close()
            if not handshake_task.done():
                handshake_task.cancel()
                with contextlib.suppress(asyncio.CancelledError):
                    await handshake_task


class HeaterActionTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.service = syncleo.HeaterService(Path(tempfile.gettempdir()) / "unused-heater-action-test")
        self.service.connected = True
        self.service.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.service.keys = syncleo.SessionKeys(bytes(16), bytes(16))
        self.commands = []

        async def capture(command, payload):
            self.commands.append((command, payload))

        self.service.send_command = capture

    async def asyncTearDown(self):
        self.service.reset_connection()

    async def test_toggle_remembers_last_non_off_mode(self):
        self.service.state["mode"] = 3
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            await self.service.handle_request({"action": "toggle"})
            await self.service.handle_request({"action": "toggle"})

        self.assertEqual(
            self.commands,
            [
                (syncleo.CMD_MODE, b"\x00"),
                (syncleo.CMD_SPEED, b"\x01"),
                (syncleo.CMD_MODE, b"\x03"),
            ],
        )
        self.assertEqual(self.service.state["mode"], 3)
        self.assertEqual(self.service.state["last_mode"], 3)

    async def test_temperature_scroll_adjustment_clamps_to_supported_range(self):
        self.service.state["target_temperature"] = 34
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            await self.service.handle_request({"action": "adjust_temperature", "delta": 4})

        self.assertEqual(self.commands, [(syncleo.CMD_TARGET_TEMPERATURE, b"\x23\x00")])
        self.assertEqual(self.service.state["target_temperature"], 35)

    async def test_nak_does_not_drop_active_session(self):
        self.service.state.update(phase="ready", configured=True)
        active_socket = self.service.sock
        output = io.StringIO()

        with contextlib.redirect_stdout(output):
            await self.service.handle_datagram(
                syncleo.build_frame(1, syncleo.FRAME_NAK, b"")
            )

        self.assertTrue(self.service.connected)
        self.assertIs(self.service.sock, active_socket)
        self.assertEqual(self.service.state["phase"], "ready")
        self.assertIn("rejected", self.service.state["error"])

    async def test_poll_updates_temperatures_only_for_configured_heater(self):
        self.service.config = {
            "host": "192.168.1.109",
            "port": 41122,
            "public_key": "ab" * 32,
            "token": "cd" * 16,
        }
        devices = [
            {
                "host": "192.168.1.110",
                "port": 41122,
                "public_key": "ef" * 32,
                "current_temperature": 10.0,
                "target_temperature": 15,
            },
            {
                "host": "192.168.1.109",
                "port": 41122,
                "public_key": "ab" * 32,
                "current_temperature": 20.5,
                "target_temperature": 24,
            }
        ]
        output = io.StringIO()
        with patch("syncleo.discover_syncleo_devices", new=AsyncMock(return_value=devices)):
            with contextlib.redirect_stdout(output):
                await self.service.poll_advertised_status()

        self.assertEqual(self.service.state["current_temperature"], 20.5)
        self.assertEqual(self.service.state["target_temperature"], 24)
        self.assertEqual(self.service.state["poll_error"], "")

    async def test_refresh_reconnects_when_session_is_missing(self):
        self.service.config = {
            "host": "192.168.1.109",
            "port": 41122,
            "public_key": "ab" * 32,
            "token": "cd" * 16,
        }
        self.service.reset_connection()
        self.service.connect = AsyncMock(return_value=True)

        await self.service.handle_request({"action": "refresh"})

        self.service.connect.assert_awaited_once_with()

    async def test_five_failed_attempts_start_reconnection_wait(self):
        self.service.config = {
            "host": "192.168.1.109",
            "port": 41122,
            "public_key": "ab" * 32,
            "token": "cd" * 16,
        }
        self.service.reset_connection()
        self.service.handshake = AsyncMock(
            side_effect=syncleo.SyncleoError("no response")
        )

        with contextlib.redirect_stdout(io.StringIO()):
            for _ in range(syncleo.RECONNECT_ATTEMPTS):
                self.assertFalse(await self.service.connect())

        self.assertEqual(self.service.reconnect_attempts, syncleo.RECONNECT_ATTEMPTS)
        self.assertGreater(self.service.retry_after, self.service.loop.time())
        self.assertEqual(self.service.state["phase"], "reconnecting")
        self.assertEqual(self.service.state["reconnect_in"], syncleo.RETRY_SECONDS)

    async def test_failed_session_refresh_uses_reconnection_retry_flow(self):
        self.service.config = {
            "host": "192.168.1.109",
            "port": 41122,
            "public_key": "ab" * 32,
            "token": "cd" * 16,
        }
        self.service.handshake = AsyncMock(
            side_effect=syncleo.SyncleoError("refresh timed out")
        )

        with contextlib.redirect_stdout(io.StringIO()):
            await self.service.handle_request({"action": "refresh"})

        self.assertEqual(self.service.state["phase"], "reconnecting")
        self.assertEqual(
            self.service.state["error"],
            "The heater session could not be refreshed. Check the device connection and saved credentials.",
        )
        self.assertEqual(self.service.reconnect_attempts, 0)
        self.assertLessEqual(self.service.retry_after, self.service.loop.time())

        self.service.handshake = AsyncMock(
            side_effect=syncleo.SyncleoError("reconnect timed out")
        )
        with contextlib.redirect_stdout(io.StringIO()):
            for _ in range(syncleo.RECONNECT_ATTEMPTS):
                self.assertFalse(await self.service.connect())

        self.assertEqual(self.service.reconnect_attempts, syncleo.RECONNECT_ATTEMPTS)
        self.assertEqual(self.service.state["reconnect_in"], syncleo.RETRY_SECONDS)


class CredentialStorageTests(unittest.IsolatedAsyncioTestCase):
    async def test_credentials_are_private_and_not_published_in_status(self):
        token = "cd" * 16
        public_key = "ab" * 32
        with tempfile.TemporaryDirectory() as temporary:
            data_dir = Path(temporary) / "heater"
            service = syncleo.HeaterService(data_dir)
            service.secure_directories()
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                service.save_config(
                    {
                        "host": "192.168.1.109",
                        "port": "41122",
                        "public_key": public_key,
                        "token": token,
                    }
                )

            self.assertEqual(stat.S_IMODE(data_dir.stat().st_mode), 0o700)
            self.assertEqual(
                stat.S_IMODE(service.config_path.stat().st_mode),
                0o600,
            )
            self.assertIn(token, service.config_path.read_text(encoding="utf-8"))
            self.assertNotIn(token, output.getvalue())
            self.assertIn(public_key, output.getvalue())
            restarted_service = syncleo.HeaterService(data_dir)
            restarted_service.load_config()
            self.assertEqual(restarted_service.config["token"], token)
            with contextlib.redirect_stdout(io.StringIO()):
                restarted_service.save_config(
                    {
                        "host": "192.168.1.109",
                        "port": "41122",
                        "public_key": public_key,
                        "token": "",
                    }
                )
            self.assertEqual(restarted_service.config["token"], token)
            service.reset_connection()
            restarted_service.reset_connection()


if __name__ == "__main__":
    unittest.main()
