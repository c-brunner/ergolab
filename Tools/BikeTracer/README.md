# Bike Tracer

A small macOS app that connects to the Renpho AI bike (or any FTMS bike) **or an FTMS treadmill** (for example a
NordicTrack running the NordicFTMS bridge), records everything it sends, runs safe tests, and produces one report with
the facts the iOS Bluetooth code needs. It replaces the manual nRF Connect session.

The machine type is detected automatically: a Treadmill Data characteristic (`2ACD`) means treadmill, an Indoor Bike
Data characteristic (`2AD2`) means bike. The Live and Tests tabs then show the matching controls.

## Build and run

```bash
cd Tools/BikeTracer
brew install xcodegen        # once
xcodegen generate
open BikeTracer.xcodeproj
```

Press Run. In the target's Signing & Capabilities tab, leave Team on "None" and the certificate on
"Sign to Run Locally". macOS asks for Bluetooth permission on first launch: allow it. If you denied it by
mistake, enable it under System Settings → Privacy & Security → Bluetooth.

The project is not committed on purpose; regenerate it with `xcodegen generate`.

## Capture session (about 10 minutes)

1. **Wake the bike** by pedalling a few turns, and close the original app and any other app connected to the bike
   (a bike usually accepts only one connection).
2. **Scan**, then click the bike (badges "FTMS" and "likely bike" help). The GATT tab fills in, and the app reads
   every readable characteristic and subscribes to every notification.
3. **Live tab:** pedal steadily at about 60–80 rpm for 30 seconds, then slower, then faster. Use "Add a note" to
   mark what you did ("easy", "hard", "stopped pedalling") so the log can be interpreted later.
4. **Tests tab:**
   - **ERG test (about 2.5 minutes):** does the bike hold 80, 120, 160 and 80 W? Pedal steadily at about 70 rpm
     for the whole test. Each 30 s step logs power, cadence and resistance every 5 s, so you can tell lag from
     "ignored".
   - **Resistance sweep (about 2 minutes):** one-byte targets (raw 100…250) and then two-byte targets (raw 300…800),
     because the bike reports a range up to 800 that one byte cannot reach. Keep pedalling at about 60 rpm and
     note how hard the pedals feel at each step.
5. **Report tab:** Refresh, then **Copy report** (or Save report…) and paste it into the chat. "Copy Swift test
   fixtures" gives packet data for unit tests.

## Tacx FE-C trainer (NEO 2T)

A Tacx trainer that uses FE-C over Bluetooth shows up in the scan (by its name) with the vendor service `6E40FEC1-…`. The Log tab decodes the messages it sends (speed, power, cadence, target power status, command status) and checks the checksum; the report lists them like any other characteristic. Pedal at 60 to 90 rpm for a minute and share the report: it shows whether the app reads the trainer's data correctly. The tracer does not send FE-C commands.

## Treadmill session (about 10 minutes)

The belt moves, so stand on the side rails, clip on the safety key and keep the treadmill's own stop button in reach.

1. Switch the treadmill on, start the NordicFTMS bridge (or whatever makes it advertise FTMS) and close every other app
   that is connected to it. **Scan**, click the treadmill (badge "likely treadmill" is only a name guess), and wait for
   "Machine type: treadmill" in the Log tab. The GATT tab should show Treadmill Data `2ACD`, Supported Speed Range `2AD4`
   and Supported Inclination Range `2AD5`.
2. **Live tab:** the tiles show speed, incline, pace, distance, heart rate, energy, elapsed time and power. The treadmill
   box has **Request control**, **Start**, **Pause**, **STOP** (also the Escape key), and target speed (km/h) and target
   incline (%) with − / + buttons in 0.5 steps. Order: request control, Start (many treadmills count down 3-2-1 before the
   belt moves), then set a speed, then an incline. Values outside the reported range are still sent, so you can see
   how the treadmill answers (the Log notes it).
3. **Tests tab** (each asks for confirmation first, Cancel / Escape / STOP BELT end it with a stop command):
   - **Treadmill speed test (about 2.5 minutes):** start, 8 s countdown allowance, targets 3, 4, 5 and 3 km/h for 25 s
     each with speed, incline and heart rate every 5 s, then 3 km/h and stop. The verdict says whether the measured speed
     matched every target within 0.3 km/h.
   - **Treadmill incline test (about 2.5 minutes):** 3 km/h, then incline 0, 2, 4, 6 and 0 % for 25 s each. The verdict
     compares the reported incline with the targets (0.5 % tolerance). The incline motor is slow, so read the paths.
4. **Report tab:** it now has the machine type, the supported ranges, whether target speed and inclination are
   advertised as supported, the Treadmill Data flags and field ranges, and the full control point transcript.
   Copy it and send it back.

Control point opcodes used: `02` set target speed (u16, 0.01 km/h), `03` set target inclination (s16, 0.1 %), `07` start,
`08 01` stop, `08 02` pause. Machine status `05` / `06` (target speed / inclination changed) are decoded in the log.
When you disconnect from a treadmill with control granted, the app sends a stop first.

## DIRCON session (treadmill over Wi-Fi, about 5 minutes)

NordicFTMS can also offer the treadmill over **DIRCON** (Wahoo Direct Connect), as a device called `KICKR RUN <id>`. DIRCON
carries the same FTMS service as Bluetooth, but over a TCP connection on your network (Bonjour service
`_wahoo-fitness-tnp._tcp`, port 36866). The **DIRCON tab** talks to it to find out whether **Start and Stop work that way**,
which they do not over Bluetooth with NordicFTMS.

1. Put the Mac and the treadmill on the same Wi-Fi or network, enable the DIRCON option of NordicFTMS, and close Zwift and
   any other app connected to the treadmill. macOS asks for **Local Network** access the first time: allow it (System
   Settings > Privacy & Security > Local Network if you denied it).
2. **DIRCON tab > Search the network**, then **Connect** next to `KICKR RUN …`. If the search finds nothing, enter the
   treadmill's IP address and port 36866 instead. The tab then discovers the service table over DIRCON, reads the speed and
   incline ranges, and subscribes to Treadmill Data, the control point, machine status and training status.
3. **Control** has the same buttons as the Live tab (request control, Start, Pause, Stop, target speed and incline,
   Escape = STOP).
4. **Run start and stop test** (asks first): request control, Start (12 s watched), 3 km/h (15 s watched), Stop (12 s
   watched). The verdict says whether Start alone moved the belt, whether only a target speed did, and whether Stop halted it.
5. **Copy DIRCON report** and paste it into the chat. Every frame is also in the Log tab (source `DIRCON`) as hex, and the
   **Raw frame** box sends a frame you type.

The frame layout (a 6 byte header: version 1, message identifier, sequence number, response code, payload length; 16 byte
UUIDs) is the one used by the open-source DIRCON implementations. The NordicFTMS page documents only the service name, so
if the treadmill answers differently, the hex in the Log shows how. The codec is `Sources/DirconProtocol.swift` and is
unit-tested by `swift test` in the main package.

## What the report contains

- Advertisement data (does the bike advertise FTMS, its name, manufacturer data)
- Full GATT table with properties, plus all static reads decoded (features, resistance range, power range, device info)
- Packet counts and rates per characteristic, flag values and value ranges of the Indoor Bike Data stream
- Up to 12 distinct raw packets per characteristic
- A transcript of everything written to the control point, every response, machine status events and your notes
- The last test result

## Safety

- The app never writes to the firmware-update service (`0xFE59`) and does not even read from or subscribe to it.
- The vendor service (`00000001-21A4-…`) is only read and subscribed to, never written.
- The only writes are to the FTMS control point: request control, start, stop, reset, target power, target
  resistance, target speed, target inclination, plus the raw box. Spin down (`0x13`) is blocked in the raw box because it starts a calibration.
- Stop the machine with the Stop button (or disconnect) when you are done.

## Notes

- Written without a compiler. Swift 5 language mode is set in `project.yml`.
- The decoders in `FTMSDecode.swift` are independent of `ErgoLabKit` on purpose, so the trace can be used to
  cross-check the iOS parser.

## Keeping the decoder in step with the app

`Sources/FTMSDecode.swift` is a deliberate copy of `ErgoLabKit/FTMS.swift` (the tracer is a separate tool and has no
dependency on the package). The app's decoding is pinned by unit tests built from real packets (R-Q002 bike data in
`ErgoLabKitTests.swift`, NordicFTMS treadmill data in `TreadmillTests.swift`). When a capture shows something new,
paste it from "Copy Swift test fixtures" into those tests first, fix `FTMS.swift`, then mirror the change here.
