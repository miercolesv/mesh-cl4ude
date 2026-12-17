# Channel surveys and advice · 0.7.0

`mesh-radio` measures one AP radio and streams the result to the Flint. LuCI then compares the eligible channels for that AP using the cost function in the [radio advice section](TRIAL.md#radio-advice). Nothing changes channel, width or power automatically.

## Run a survey

On the AP, off-peak, one radio at a time:

```sh
mesh-radio list                       # AP interfaces, frequency, width, last survey age
mesh-radio survey phy1-ap0 --yes      # scan once and save the result
```

A survey takes the radio off its channel for a few seconds. Clients on that radio can notice a short gap, which is why it needs `--yes` and never runs from a service. The output omits SSIDs and BSSIDs. The file is kept in RAM under /var/run/mesh-radio for 15 minutes. While it is fresh, the agent adds it to the stream (snapshot version 4). Use `--no-save` to print the JSON only, for example to upload it on the Radio advice page.

## What is measured

- **Busy time per 20 MHz channel during the scan.** Some drivers keep cumulative counters, which always grow on the operating channel. For those the survey uses the change across the scan. Others report only the last dwell and start again at each scan. For those it uses the new reading. A bonded block (40, 80 or 160 MHz) counts as busy as its busiest part.
- **Regulatory flags** come from the driver for the active domain. A block is allowed only if every sub-channel is enabled and not no-IR, unless it is a radar channel. DFS blocks are listed but the comparison skips them.
- **Neighbouring radios** come from the scan results: primary, centre and width from the HT, VHT and HE operation elements, and signal in dBm. Several SSIDs from one radio count once. Our own BSSs are excluded. Other mesh APs are included, because they compete for the same airtime.
- One candidate per block: the current primary for the current block, otherwise the quietest sub-channel.

Supported: 20 MHz on 2.4 GHz and 20–160 MHz on 5 GHz. 6 GHz and 2.4 GHz at 40 MHz are refused.

## Read the advice

Under LuCI → Status → Mesh topology → **Radio advice**, **Measured surveys** shows each fresh survey with a ranked table. Cost is 50% busy fraction plus 40% weighted overlap, plus 0.10 for changing. The page holds the current channel unless the best block is at least 0.10 better and no other block ties with it. Change one AP, wait for it to settle, then survey the others again before acting on their advice. Neighbouring APs react to your change too.

## Evidence

The survey ran on an emulated OpenWrt 25.12.6 router with simulated radios. Real hostapd beacons were parsed as an 80 MHz neighbour on 5745/5775 MHz, the regulatory flags matched the US domain, and a second survey with per-dwell counters returned the same blocks. The streamed survey reached `ubus call meshmon status`. Not measured: mt76 counter behaviour on the Cudy and Flint radios, and the client-visible gap during a scan.
