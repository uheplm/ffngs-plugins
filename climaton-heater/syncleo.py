#!/usr/bin/env python3
"""Local Syncleo UDP client for the type-46 RusClimate heater."""

from __future__ import annotations

import argparse
import asyncio
import hashlib
import ipaddress
import json
import math
import os
import re
import shlex
import socket
import struct
from pathlib import Path
from typing import Any

try:
    from cryptography.hazmat.primitives import padding
    from cryptography.hazmat.primitives.asymmetric import x25519
    from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
    from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat
except ImportError:
    padding = None
    x25519 = None
    Cipher = None
    algorithms = None
    modes = None
    Encoding = None
    PublicFormat = None


FRAME_ACK = 0
FRAME_CMD = 1
FRAME_NAK = 0xFF
CMD_HANDSHAKE = 0x00
CMD_MODE = 0x01
CMD_TARGET_TEMPERATURE = 0x02
CMD_SPEED = 0x0F
CMD_CURRENT_TEMPERATURE = 0x14
CMD_PROGRAM_DATA = 0x42
MIN_TEMPERATURE = 5
MAX_TEMPERATURE = 35
KEEPALIVE_SECONDS = 10
STATUS_POLL_SECONDS = 30
RETRY_SECONDS = 10
RECONNECT_ATTEMPTS = 5
RECONNECT_STATUS_INTERVAL = 1
HANDSHAKE_TIMEOUT = 3


class SyncleoError(Exception):
    pass


class SessionKeys:
    def __init__(self, tx_iv_base: bytes, tx_key_base: bytes) -> None:
        self.tx_iv_base = tx_iv_base
        self.tx_key_base = tx_key_base

    @property
    def rx_key_base(self) -> bytes:
        return self.tx_iv_base

    @property
    def rx_iv_base(self) -> bytes:
        return self.tx_key_base

    def tx_key_iv(self, sequence: int) -> tuple[bytes, bytes]:
        return (
            rotate_left(self.tx_key_base, sequence & 0x0F),
            rotate_left(self.tx_iv_base, (sequence >> 4) & 0x0F),
        )

    def rx_key_iv(self, sequence: int) -> tuple[bytes, bytes]:
        return (
            rotate_left(self.rx_key_base, sequence & 0x0F),
            rotate_left(self.rx_iv_base, (sequence >> 4) & 0x0F),
        )


def rotate_left(data: bytes, count: int) -> bytes:
    count %= len(data)
    return data[count:] + data[:count]


def pkcs7_pad(data: bytes) -> bytes:
    if padding is None:
        raise SyncleoError("Install the Python cryptography package to use this plugin.")
    padder = padding.PKCS7(128).padder()
    return padder.update(data) + padder.finalize()


def pkcs7_unpad(data: bytes) -> bytes:
    if padding is None:
        raise SyncleoError("Install the Python cryptography package to use this plugin.")
    unpadder = padding.PKCS7(128).unpadder()
    return unpadder.update(data) + unpadder.finalize()


def aes_cbc_encrypt(key: bytes, iv: bytes, data: bytes, *, pad: bool) -> bytes:
    if Cipher is None or algorithms is None or modes is None:
        raise SyncleoError("Install the Python cryptography package to use this plugin.")
    content = pkcs7_pad(data) if pad else data
    if len(content) % 16:
        raise ValueError("AES-CBC input length must be a multiple of 16 bytes.")
    encryptor = Cipher(algorithms.AES(key), modes.CBC(iv)).encryptor()
    return encryptor.update(content) + encryptor.finalize()


def aes_cbc_decrypt(key: bytes, iv: bytes, data: bytes, *, unpad: bool) -> bytes:
    if Cipher is None or algorithms is None or modes is None:
        raise SyncleoError("Install the Python cryptography package to use this plugin.")
    decryptor = Cipher(algorithms.AES(key), modes.CBC(iv)).decryptor()
    content = decryptor.update(data) + decryptor.finalize()
    return pkcs7_unpad(content) if unpad else content


def derive_session_keys(
    peer_public_reversed_hex: str, private_key: Any | None = None
) -> tuple[bytes, SessionKeys]:
    if x25519 is None or Encoding is None or PublicFormat is None:
        raise SyncleoError("Install the Python cryptography package to use this plugin.")
    peer_public = bytes.fromhex(peer_public_reversed_hex)[::-1]
    private = private_key or x25519.X25519PrivateKey.generate()
    local_public = private.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)
    shared = private.exchange(x25519.X25519PublicKey.from_public_bytes(peer_public))
    digest = hashlib.sha256(shared[::-1]).digest()
    return local_public[::-1], SessionKeys(digest[:16], digest[16:])


def build_frame(sequence: int, frame_type: int, payload: bytes) -> bytes:
    return bytes((sequence & 0xFF, frame_type & 0xFF)) + struct.pack("<H", len(payload)) + payload


def parse_frame(packet: bytes) -> tuple[int, int, bytes] | None:
    if len(packet) < 4:
        return None
    sequence, frame_type = packet[0], packet[1]
    size = struct.unpack("<H", packet[2:4])[0]
    if len(packet) != size + 4:
        return None
    return sequence, frame_type, packet[4:]


def encode_command(sequence: int, command: int, payload: bytes, keys: SessionKeys) -> bytes:
    key, iv = keys.tx_key_iv(sequence)
    encrypted = aes_cbc_encrypt(key, iv, bytes((sequence & 0xFF, command & 0xFF)) + payload, pad=True)
    return build_frame(sequence, FRAME_CMD, encrypted)


def encode_ack(sequence: int, keys: SessionKeys) -> bytes:
    key, iv = keys.tx_key_iv(sequence)
    encrypted = aes_cbc_encrypt(key, iv, bytes((sequence & 0xFF,)), pad=True)
    return build_frame(sequence, FRAME_ACK, encrypted)


def decode_command(sequence: int, payload: bytes, keys: SessionKeys) -> bytes:
    key, iv = keys.rx_key_iv(sequence)
    plain = aes_cbc_decrypt(key, iv, payload, unpad=True)
    if not plain or plain[0] != (sequence & 0xFF):
        raise ValueError("Syncleo response sequence mismatch.")
    return plain[1:]


def encode_temperature(value: Any) -> bytes:
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise ValueError("Temperature must be a whole number from 5 to 35 C.")
    if not float(value).is_integer() or not MIN_TEMPERATURE <= value <= MAX_TEMPERATURE:
        raise ValueError("Temperature must be a whole number from 5 to 35 C.")
    return bytes((int(value), 0))


def encode_mode(value: Any) -> int:
    if isinstance(value, bool) or not isinstance(value, int) or value not in range(5):
        raise ValueError("Mode must be 0 (off) or one of the heater modes 1 through 4.")
    return value


def validate_config(request: dict[str, Any]) -> dict[str, Any]:
    host = request.get("host")
    if not isinstance(host, str):
        raise ValueError("Enter the heater's IPv4 address.")
    try:
        normalized_host = str(ipaddress.IPv4Address(host.strip()))
    except ipaddress.AddressValueError as exc:
        raise ValueError("Enter a valid heater IPv4 address.") from exc

    raw_port = request.get("port", 41122)
    if isinstance(raw_port, bool) or re.fullmatch(r"[0-9]{1,5}", str(raw_port)) is None:
        raise ValueError("UDP port must be a number from 1 to 65535.")
    port = int(raw_port)
    if not 1 <= port <= 65535:
        raise ValueError("UDP port must be a number from 1 to 65535.")
    address = ipaddress.IPv4Address(normalized_host)
    if not (address.is_private or address.is_link_local):
        raise ValueError("Use a private or link-local IPv4 address for the local heater.")

    public_key = request.get("public_key")
    token = request.get("token")
    if not isinstance(public_key, str) or re.fullmatch(r"[0-9a-fA-F]{64}", public_key.strip()) is None:
        raise ValueError("Device public key must contain exactly 64 hexadecimal characters.")
    if not isinstance(token, str) or re.fullmatch(r"[0-9a-fA-F]{32}", token.strip()) is None:
        raise ValueError("Device token must contain exactly 32 hexadecimal characters.")

    return {
        "host": normalized_host,
        "port": port,
        "public_key": public_key.strip().lower(),
        "token": token.strip().lower(),
    }


def parse_discovery_output(output: str) -> list[dict[str, Any]]:
    devices: dict[tuple[str, int, str], dict[str, Any]] = {}
    for line in output.splitlines():
        fields = line.split(";", 9)
        if (
            len(fields) != 10
            or fields[0] != "="
            or fields[2] != "IPv4"
            or fields[4].rstrip(".").lower() != "_syncleo._udp"
        ):
            continue
        try:
            txt_records = shlex.split(fields[9], comments=False)
            txt = {
                key: value
                for record in txt_records
                for key, separator, value in (record.partition("="),)
                if separator
            }
            host = str(ipaddress.IPv4Address(fields[7]))
            port = int(fields[8])
        except (ValueError, IndexError):
            continue
        public_key = txt.get("public", "").lower()
        if (
            txt.get("vendor", "").lower() != "rusclimate"
            or txt.get("devtype") != "46"
            or txt.get("basetype") != "46"
            or txt.get("protocol") != "3"
            or re.fullmatch(r"[0-9a-f]{64}", public_key) is None
            or not 1 <= port <= 65535
        ):
            continue
        address = ipaddress.IPv4Address(host)
        if not (address.is_private or address.is_link_local):
            continue
        current_temperature = txt.get("000000000000.temperature")
        target_temperature = txt.get("000000000000.target_temp")
        key = (host, port, public_key)
        device = {
            "name": fields[3],
            "host": host,
            "port": port,
            "public_key": public_key,
            "firmware": txt.get("firmware", ""),
        }
        try:
            current_value = float(current_temperature) if current_temperature is not None else None
        except ValueError:
            current_value = None
        if current_value is not None and 0 <= current_value <= 60:
            device["current_temperature"] = current_value
        try:
            target_value = float(target_temperature) if target_temperature is not None else None
        except ValueError:
            target_value = None
        if target_value is not None and MIN_TEMPERATURE <= target_value <= MAX_TEMPERATURE:
            device["target_temperature"] = int(round(target_value))
        devices[key] = device
    return sorted(devices.values(), key=lambda device: (device["name"], device["host"], device["port"]))


def parse_heating_power_percent(program_data: bytes) -> int | None:
    if len(program_data) < 2 or program_data[0] != 0 or program_data[1] > 10:
        return None
    return program_data[1] * 10


async def discover_syncleo_devices() -> list[dict[str, Any]]:
    try:
        process = await asyncio.create_subprocess_exec(
            "avahi-browse",
            "--resolve",
            "--parsable",
            "--terminate",
            "_syncleo._udp",
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.PIPE,
        )
    except FileNotFoundError as exc:
        raise SyncleoError("Install avahi-browse to discover local Syncleo heaters.") from exc
    except OSError as exc:
        raise SyncleoError("Could not start avahi-browse.") from exc

    try:
        stdout, _ = await asyncio.wait_for(process.communicate(), timeout=8)
    except asyncio.TimeoutError as exc:
        process.kill()
        await process.communicate()
        raise SyncleoError("Syncleo service discovery timed out.") from exc
    if process.returncode != 0:
        raise SyncleoError("avahi-browse could not query local services. Check that Avahi is running.")
    return parse_discovery_output(stdout.decode("utf-8", errors="replace"))


class HeaterService:
    def __init__(self, data_dir: Path) -> None:
        self.data_dir = data_dir
        self.runtime_dir = data_dir / "runtime"
        self.config_path = data_dir / "credentials.json"
        self.config: dict[str, Any] | None = None
        self.sock: socket.socket | None = None
        self.keys: SessionKeys | None = None
        self.sequence = 0
        self.next_keepalive = 0.0
        self.retry_after = 0.0
        self.reconnect_attempts = 0
        self.next_reconnect_status = 0.0
        self.connected = False
        self.stopping = False
        self.last_mode = 1
        self.next_status_poll = 0.0
        self.loop = asyncio.get_running_loop()
        self.state: dict[str, Any] = {
            "phase": "starting",
            "configured": False,
            "busy": False,
            "current_temperature": None,
            "target_temperature": None,
            "mode": None,
            "last_mode": self.last_mode,
            "heating_power_percent": None,
            "poll_error": "",
            "discovering": False,
            "discovery_revision": 0,
            "discovered_devices": [],
            "discovery_error": "",
            "error": "",
            "reconnect_in": 0,
        }

    def emit(self) -> None:
        value = dict(self.state)
        value["runtime"] = str(self.runtime_dir)
        if self.config is not None:
            value["configured"] = True
            value["host"] = self.config["host"]
            value["port"] = self.config["port"]
            value["public_key"] = self.config["public_key"]
        print(json.dumps({"kind": "status", "value": value}, separators=(",", ":")), flush=True)

    def set_error(self, message: str, phase: str = "error") -> None:
        self.state["phase"] = phase
        self.state["error"] = message
        self.state["busy"] = False
        self.emit()

    def secure_directories(self) -> None:
        self.data_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
        os.chmod(self.data_dir, 0o700)
        self.runtime_dir.mkdir(mode=0o700, exist_ok=True)
        os.chmod(self.runtime_dir, 0o700)

    def load_config(self) -> None:
        if not self.config_path.exists():
            self.config = None
            self.state.update(
                phase="unconfigured",
                configured=False,
                error="",
                current_temperature=None,
                target_temperature=None,
                mode=None,
                heating_power_percent=None,
                poll_error="",
                reconnect_in=0,
            )
            return
        try:
            os.chmod(self.config_path, 0o600)
            contents = json.loads(self.config_path.read_text(encoding="utf-8"))
            self.config = validate_config(contents)
            self.state.update(phase="connecting", configured=True, error="")
        except (OSError, ValueError, json.JSONDecodeError):
            self.config = None
            self.state.update(phase="error", configured=False, error="Saved credentials are invalid or unreadable.")

    def save_config(self, request: dict[str, Any]) -> None:
        token = request.get("token")
        if (not isinstance(token, str) or not token.strip()) and self.config is not None:
            request = {**request, "token": self.config["token"]}
        config = validate_config(request)
        encoded = json.dumps(config, separators=(",", ":")).encode("utf-8")
        flags = os.O_WRONLY | os.O_CREAT | os.O_TRUNC
        descriptor = os.open(self.config_path, flags, 0o600)
        try:
            os.fchmod(descriptor, 0o600)
            with os.fdopen(descriptor, "wb", closefd=False) as file:
                file.write(encoded)
                file.flush()
                os.fsync(file.fileno())
        finally:
            os.close(descriptor)
        self.config = config
        self.state.update(
            phase="connecting",
            configured=True,
            busy=False,
            host=config["host"],
            port=config["port"],
            error="",
            current_temperature=None,
            target_temperature=None,
            mode=None,
            heating_power_percent=None,
            poll_error="",
        )
        self.reset_connection()
        self.retry_after = 0.0
        self.reconnect_attempts = 0
        self.next_reconnect_status = 0.0
        self.state["reconnect_in"] = 0
        self.emit()

    def reset_connection(self) -> None:
        self.connected = False
        self.keys = None
        self.sequence = 0
        self.next_keepalive = 0.0
        if self.sock is not None:
            self.sock.close()
            self.sock = None

    async def poll_advertised_status(self) -> None:
        if self.config is None:
            return
        try:
            devices = await discover_syncleo_devices()
        except SyncleoError as exc:
            self.state["poll_error"] = str(exc)
            self.emit()
            return

        device = next(
            (
                candidate
                for candidate in devices
                if candidate["host"] == self.config["host"]
                and candidate["port"] == self.config["port"]
                and candidate["public_key"] == self.config["public_key"]
            ),
            None,
        )
        if device is None:
            self.state["poll_error"] = "The configured heater did not answer the local status poll."
        else:
            for key in ("current_temperature", "target_temperature"):
                if key in device:
                    self.state[key] = device[key]
            self.state["poll_error"] = ""
        self.emit()

    async def process_requests(self) -> None:
        try:
            requests = sorted(self.runtime_dir.glob("*.json"))
        except OSError:
            self.set_error("Could not read the private request directory.")
            return

        for path in requests:
            try:
                request = json.loads(path.read_text(encoding="utf-8"))
            except (OSError, json.JSONDecodeError):
                request = None
            finally:
                try:
                    path.unlink()
                except OSError:
                    pass
            if not isinstance(request, dict):
                self.set_error("A plugin request could not be read.")
                continue
            await self.handle_request(request)

    async def handle_request(self, request: dict[str, Any]) -> None:
        action = request.get("action")
        if action == "configure":
            try:
                self.save_config(request)
            except (OSError, ValueError) as exc:
                self.set_error(str(exc))
            return
        if action == "forget":
            self.reset_connection()
            try:
                self.config_path.unlink(missing_ok=True)
            except OSError:
                self.set_error("Could not remove saved credentials.")
                return
            self.config = None
            self.reconnect_attempts = 0
            self.retry_after = 0.0
            self.state.update(
                phase="unconfigured",
                configured=False,
                host=None,
                port=None,
                current_temperature=None,
                target_temperature=None,
                mode=None,
                heating_power_percent=None,
                poll_error="",
                error="",
                reconnect_in=0,
            )
            self.emit()
            return
        if action == "refresh":
            if self.config is None:
                self.state.update(phase="unconfigured", configured=False, error="")
                self.emit()
            elif self.connected and self.sock is not None and self.keys is not None:
                try:
                    await self.handshake()
                except (OSError, SyncleoError, ValueError):
                    self.connection_failed(
                        "The heater session could not be refreshed. Check the device connection and saved credentials."
                    )
            else:
                await self.connect()
            return
        if action == "toggle":
            current_mode = self.state.get("mode")
            if isinstance(current_mode, bool) or not isinstance(current_mode, int) or current_mode not in range(5):
                self.set_error("The heater mode is not available yet. Wait for its next status update.")
                return
            mode = self.last_mode if current_mode == 0 else 0
            request = {**request, "mode": mode}
            action = "set_mode"
        if action == "adjust_temperature":
            delta = request.get("delta")
            if isinstance(delta, bool) or not isinstance(delta, int) or delta == 0 or abs(delta) > 30:
                self.set_error("Temperature adjustment must be a non-zero whole number of degrees.")
                return
            current_temperature = self.state.get("target_temperature")
            if isinstance(current_temperature, bool) or not isinstance(current_temperature, int):
                current_temperature = 24
            temperature = max(MIN_TEMPERATURE, min(MAX_TEMPERATURE, current_temperature + delta))
            request = {**request, "temperature": temperature}
            action = "set_temperature"
        if action == "discover":
            self.state.update(
                discovering=True,
                discovered_devices=[],
                discovery_error="",
            )
            self.emit()
            try:
                devices = await discover_syncleo_devices()
            except SyncleoError as exc:
                devices = []
                self.state["discovery_error"] = str(exc)
            else:
                if not devices:
                    self.state["discovery_error"] = "No type-46 RusClimate heater was found on the local Syncleo service."
            self.state.update(
                discovering=False,
                discovery_revision=self.state["discovery_revision"] + 1,
                discovered_devices=devices,
            )
            self.emit()
            return
        if action in ("set_temperature", "set_mode"):
            if not self.connected or self.sock is None or self.keys is None:
                if self.config is None or not await self.connect():
                    if self.config is None:
                        self.set_error("Configure the heater before sending a control command.")
                    return
            if self.state.get("busy") is True:
                self.set_error("A heater command is already in progress.")
                return
            self.state["busy"] = True
            self.emit()
            try:
                if action == "set_temperature":
                    payload = encode_temperature(request.get("temperature"))
                    await self.send_command(CMD_TARGET_TEMPERATURE, payload)
                    self.state["target_temperature"] = int(request["temperature"])
                else:
                    mode = encode_mode(request.get("mode"))
                    current_mode = self.state.get("mode")
                    if mode == 0 and isinstance(current_mode, int) and not isinstance(current_mode, bool) and current_mode in range(1, 5):
                        self.last_mode = current_mode
                    if mode != 0:
                        await self.send_command(CMD_SPEED, b"\x01")
                    await self.send_command(CMD_MODE, bytes((mode,)))
                    self.state["mode"] = mode
                    if mode != 0:
                        self.last_mode = mode
                    self.state["last_mode"] = self.last_mode
            except (OSError, SyncleoError) as exc:
                self.connection_failed(str(exc))
                return
            except ValueError as exc:
                self.set_error(str(exc))
                return
            self.state["error"] = ""
            self.state["busy"] = False
            self.emit()
            return
        self.set_error("Unsupported heater request.")

    async def send_datagram(self, packet: bytes) -> None:
        if self.sock is None or self.config is None:
            raise SyncleoError("The heater is not connected.")
        await self.loop.sock_sendto(self.sock, packet, (self.config["host"], self.config["port"]))

    async def receive_from_heater(self, timeout: float) -> bytes:
        if self.sock is None or self.config is None:
            raise SyncleoError("The heater is not connected.")
        deadline = self.loop.time() + timeout
        while True:
            remaining = deadline - self.loop.time()
            if remaining <= 0:
                raise TimeoutError("No response from the heater.")
            packet, address = await asyncio.wait_for(
                self.loop.sock_recvfrom(self.sock, 2048), timeout=remaining
            )
            if address[0] == self.config["host"] and address[1] == self.config["port"]:
                return packet

    async def handshake(self) -> None:
        if self.sock is None or self.config is None:
            raise SyncleoError("The heater is not connected.")
        phone_public, keys = derive_session_keys(self.config["public_key"])
        token = bytes.fromhex(self.config["token"])
        encrypted_token = aes_cbc_encrypt(
            keys.tx_key_base, keys.tx_iv_base, token, pad=False
        )
        payload = bytes((CMD_HANDSHAKE,)) + phone_public + encrypted_token
        await self.send_datagram(build_frame(0, FRAME_CMD, payload))

        response = await self.receive_from_heater(HANDSHAKE_TIMEOUT)
        parsed = parse_frame(response)
        if parsed is None:
            raise SyncleoError("The heater returned an invalid handshake response.")
        sequence, frame_type, response_payload = parsed
        if frame_type == FRAME_NAK:
            raise SyncleoError("The heater rejected the connection. Check the saved device details.")
        if frame_type == FRAME_ACK and len(response_payload) == 16:
            key, iv = keys.rx_key_iv(sequence)
            plain = aes_cbc_decrypt(key, iv, response_payload, unpad=True)
            if not plain or plain[0] != sequence:
                raise SyncleoError("The heater rejected the connection. Check the saved device details.")
            self.keys = keys
            self.sequence = (sequence + 1) & 0xFF
        elif frame_type == FRAME_CMD:
            plain = decode_command(sequence, response_payload, keys)
            if not plain or plain[0] != CMD_HANDSHAKE:
                raise SyncleoError("The heater returned an unexpected handshake response.")
            await self.send_datagram(encode_ack(sequence, keys))
            self.keys = keys
            self.sequence = (sequence + 1) & 0xFF
        else:
            raise SyncleoError("The heater returned an unsupported handshake response.")

        self.connected = True
        self.next_keepalive = self.loop.time() + KEEPALIVE_SECONDS
        self.retry_after = 0.0
        self.reconnect_attempts = 0
        self.next_reconnect_status = 0.0
        self.state.update(
            phase="ready",
            configured=True,
            error="",
            reconnect_in=0,
        )
        self.emit()

    async def send_command(self, command: int, payload: bytes) -> None:
        if self.keys is None:
            raise SyncleoError("The heater session is not ready.")
        await self.send_datagram(encode_command(self.sequence, command, payload, self.keys))
        self.sequence = (self.sequence + 1) & 0xFF

    async def handle_datagram(self, packet: bytes) -> None:
        if self.keys is None or self.sock is None:
            return
        parsed = parse_frame(packet)
        if parsed is None:
            return
        sequence, frame_type, payload = parsed
        if frame_type == FRAME_NAK:
            self.state.update(
                phase="ready",
                configured=True,
                busy=False,
                error="The heater rejected a protocol frame; the connection remains active.",
            )
            self.emit()
            return
        if frame_type != FRAME_CMD or not payload:
            return
        try:
            plain = decode_command(sequence, payload, self.keys)
        except (ValueError, SyncleoError):
            return
        if not plain:
            return
        await self.send_datagram(encode_ack(sequence, self.keys))
        self.next_keepalive = self.loop.time() + KEEPALIVE_SECONDS
        command, data = plain[0], plain[1:]
        if command == CMD_HANDSHAKE:
            return
        if command == CMD_CURRENT_TEMPERATURE and len(data) >= 2:
            temperature = data[0] + data[1] / 100
            if 0 <= temperature <= 60:
                self.state["current_temperature"] = temperature
        elif command == CMD_TARGET_TEMPERATURE and len(data) >= 2:
            temperature = int.from_bytes(data[:2], "little")
            if MIN_TEMPERATURE <= temperature <= MAX_TEMPERATURE:
                self.state["target_temperature"] = temperature
        elif command == CMD_PROGRAM_DATA:
            power = parse_heating_power_percent(data)
            if power is not None:
                self.state["heating_power_percent"] = power
        elif command == CMD_MODE and data:
            if data[0] in range(5):
                self.state["mode"] = data[0]
                if data[0] != 0:
                    self.last_mode = data[0]
                    self.state["last_mode"] = self.last_mode
        self.state.update(phase="ready", configured=True, error="")
        self.emit()

    def connection_failed(self, message: str) -> None:
        self.reset_connection()
        self.retry_after = self.loop.time()
        self.reconnect_attempts = 0
        self.next_reconnect_status = 0.0
        if "No response" in message or "handshake response" in message.lower():
            message = "No valid response from the heater. Check its address, port, public key, token, and Wi-Fi connection."
        self.state.update(
            phase="reconnecting",
            configured=self.config is not None,
            busy=False,
            error=message,
            reconnect_in=0,
        )
        self.emit()

    async def connect(self) -> bool:
        if self.config is None or self.loop.time() < self.retry_after:
            return False
        if self.reconnect_attempts >= RECONNECT_ATTEMPTS:
            self.reconnect_attempts = 0
        phase = "connecting" if self.state.get("phase") in ("starting", "connecting") else "reconnecting"
        self.state.update(phase=phase, configured=True, error="", reconnect_in=0)
        self.emit()
        try:
            if self.sock is None:
                self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
                self.sock.setblocking(False)
            await self.handshake()
            self.retry_after = 0.0
            return True
        except (OSError, SyncleoError, ValueError, TimeoutError, asyncio.TimeoutError):
            self.reset_connection()
            self.reconnect_attempts += 1
            if self.reconnect_attempts >= RECONNECT_ATTEMPTS:
                self.retry_after = self.loop.time() + RETRY_SECONDS
                reconnect_in = RETRY_SECONDS
            else:
                self.retry_after = self.loop.time()
                reconnect_in = 0
            self.state.update(
                phase="reconnecting",
                configured=True,
                busy=False,
                error="No valid response from the heater. Check its address, port, public key, token, and Wi-Fi connection.",
                reconnect_in=reconnect_in,
            )
            self.emit()
            return False

    async def run(self) -> None:
        self.secure_directories()
        self.load_config()
        self.emit()
        while not self.stopping:
            await self.process_requests()
            if self.config is None:
                await asyncio.sleep(0.2)
                continue
            if self.sock is None:
                now = self.loop.time()
                remaining = self.retry_after - now
                if remaining > 0:
                    if now >= self.next_reconnect_status:
                        self.state["reconnect_in"] = math.ceil(remaining)
                        self.emit()
                        self.next_reconnect_status = now + RECONNECT_STATUS_INTERVAL
                    await asyncio.sleep(min(RECONNECT_STATUS_INTERVAL, remaining))
                    continue
                await self.connect()
                continue
            if self.loop.time() >= self.next_status_poll:
                await self.poll_advertised_status()
                self.next_status_poll = self.loop.time() + STATUS_POLL_SECONDS
            if self.connected and self.loop.time() >= self.next_keepalive:
                try:
                    await self.handshake()
                except (OSError, SyncleoError, ValueError, TimeoutError, asyncio.TimeoutError):
                    self.connection_failed(
                        "The heater session could not be refreshed. Check the device connection and saved credentials."
                    )
                continue
            try:
                packet = await asyncio.wait_for(
                    self.loop.sock_recvfrom(self.sock, 2048), timeout=0.25
                )
                data, address = packet
                if address[0] == self.config["host"] and address[1] == self.config["port"]:
                    await self.handle_datagram(data)
            except asyncio.TimeoutError:
                continue
            except OSError as exc:
                self.connection_failed(str(exc))


async def watch(data_dir: Path) -> None:
    if Cipher is None or x25519 is None:
        print(
            json.dumps(
                {
                    "kind": "status",
                    "value": {
                        "phase": "error",
                        "configured": False,
                        "error": "Install the Python cryptography package to use this plugin.",
                    },
                },
                separators=(",", ":"),
            ),
            flush=True,
        )
        return
    try:
        await HeaterService(data_dir).run()
    except OSError:
        print(
            json.dumps(
                {
                    "kind": "status",
                    "value": {
                        "phase": "error",
                        "configured": False,
                        "error": "Could not prepare the plugin's private data directory.",
                    },
                },
                separators=(",", ":"),
            ),
            flush=True,
        )


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--watch", action="store_true", required=True)
    parser.add_argument("--data", required=True)
    args = parser.parse_args()
    try:
        asyncio.run(watch(Path(args.data)))
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
