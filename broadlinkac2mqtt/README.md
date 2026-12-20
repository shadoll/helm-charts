# broadlinkac2mqtt

Helm chart for [ArtemVladimirov/broadlinkac2mqtt](https://github.com/ArtemVladimirov/broadlinkac2mqtt). The application reads the state of Broadlink AC units by UDP and publishes it to MQTT. It also gives Home Assistant MQTT discovery.

## How it works

- The chart makes the file `/config/config.yml` from the value `config`. The keys of `config` are the keys of the application (`service`, `mqtt`, `devices`). The chart does not rename them.
- The pod uses `hostNetwork` by default. The application sends UDP packets to the AC units in the LAN.
- The image tag is `Chart.appVersion`. The script `scripts/update-charts.sh` updates it from the GitHub releases (annotation `version-source`). To hold a version, set `image.tag`.
- The image has no shell. The chart has no probes.

## MQTT password

Set `existingSecret` and `passwordKey`. An init container writes the password into `config.mqtt.password`. The chart never creates the secret. Without `existingSecret`, the chart uses `config.mqtt.password`.

## Values

| Value | Default | Description |
| --- | --- | --- |
| `image.repository` | `ghcr.io/artemvladimirov/broadlinkac2mqtt` | Image |
| `image.tag` | `""` | Empty: `Chart.appVersion` |
| `hostNetwork` | `true` | Use the network of the node |
| `existingSecret` | `""` | Secret with the MQTT password |
| `passwordKey` | `MQTT_PASSWORD` | Key in the secret |
| `config` | see `values.yaml` | Content of `config.yml` |
| `config.devices[].invert_display` | `false` | `true` swaps ON and OFF of the screen switch |
| `nodeSelector`, `tolerations`, `affinity` | empty | Scheduling |

Write each `mac` as a quoted string. A MAC address of digits only is a number in YAML.

## Example

```yaml
existingSecret: broadlinkac2mqtt-secrets
config:
  mqtt:
    broker: "mqtt://192.168.10.2:1883"
    user: mqtt
  devices:
    - ip: 192.168.3.192
      mac: "24DFA783F617"
      name: YR Air Conditioner
      port: 80
      temperature_unit: C
      invert_display: true
```
