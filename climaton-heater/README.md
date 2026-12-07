# ClimatOn Heater

Monitor and control a local Syncleo-compatible RusClimate heater from Noctalia. Temperature and mode arrive over the heater's authenticated UDP push session; advertised temperatures are also refreshed from local mDNS every 30 seconds. Heating power is read from the heater's program-data push updates. Commands are sent only when you use a panel or widget control.

## Plugin

| Field | Value |
| --- | --- |
| ID | `ffngs/climaton-heater` |
| Entries | Bar widget: `status`; panel: `control`; service: `syncleo` |

## Requirements

Install `python3`, `avahi-browse`, and the Python `cryptography` package (on Arch Linux, `python-cryptography`). The heater must be reachable over the local network and advertise its Syncleo service. The ClimatOn device token is also required.

## Usage

Add the **ClimatOn Heater** widget to the bar. Click it to open the controls, right-click to toggle the heater between Off and its last active mode, and scroll vertically to adjust the target temperature in one-degree steps. Hover over the widget to see the current and target temperatures and heating power. The control panel shows heating power as ten stripes, with each stripe representing 10%.

When no heater is configured, open the control panel, select the gear button, and the settings panel searches for the local service and fills the connection fields automatically:

- If exactly one compatible heater is found, its IPv4 address, UDP port, and 64-character `public=` key are filled in.
- If multiple compatible heaters are found, choose **Use** beside the intended device.
- Enter the 32-character device token associated with the heater in ClimatOn.
- Choose **Discover heater** to search again.

Choose **Save and connect**. Discovery queries only the local `_syncleo._udp` mDNS service and filters for RusClimate type-46 devices. The panel displays the reported current temperature and mode. The target-temperature slider is limited to 5–35 C; changing it sends the selected whole-degree value. The mode buttons select Off, Comfort, Eco, Away, or Hands.

The panel can also be opened with:

```sh
noctalia msg panel-toggle ffngs/climaton-heater:control
```

## Notes

- Discovery is an explicit Avahi query for the `_syncleo._udp` mDNS service. The plugin does not scan IP ranges or contact a cloud service; heater communication is local UDP to the selected IPv4 address and port only.
- The token is never passed in process arguments or written to Noctalia logs. It is stored as plaintext in `credentials.json` in the plugin's private data directory, with directory permissions `0700` and file permissions `0600`. Use **Forget credentials** to remove it.
- The displayed heating-power percentage is the heater's reported output level, not a measurement of electrical consumption in watts.
- On connection loss, the service makes five immediate handshake attempts, then waits 10 seconds before retrying. The control panel dims its controls and shows a reconnection countdown during this process.
- The protocol uses X25519 key exchange and AES-CBC session encryption as implemented by the Syncleo protocol. The plugin is based on the publicly documented, community-maintained [Syncleo integration](https://github.com/samoswall/Syncleo); compatibility with this specific heater firmware has not been independently guaranteed.
- Heater-control commands are sent only after an explicit panel action. The service maintains a local UDP session to receive device updates and uses a periodic handshake as a keepalive.
