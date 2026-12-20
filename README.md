<p align="center"><img src="Icon/icon-1024.png" width="96" alt="NetScanner"></p>

# NetScanner

**English** · [繁體中文](README.zh-TW.md) · [Download the latest release](https://github.com/huan5678/NetScanner/releases/latest) · [Report an issue](https://github.com/huan5678/NetScanner/issues/new)

NetScanner is a native macOS LAN scanner for network administrators and field engineers. Keep separate device lists for each site, track connection drops, inspect switch traffic with SNMP, and compare Modbus TCP register values in one window.

**macOS 14 or later** · Apple silicon and Intel · English, Traditional Chinese, Simplified Chinese, Japanese, Korean

![The Sites menu shows two matching networks while the host list displays device names and locations for the current site](docs/screenshots/sites-en.jpg)

*Both plants use 192.168.1.0/24. NetScanner lists the matching sites and lets you choose which device records to open. All screenshots use sample data.*

## Download and update

Open [GitHub Releases](https://github.com/huan5678/NetScanner/releases/latest) and expand **Assets**. To identify your Mac, choose the Apple menu → **About This Mac**.

| Your Mac | Choose the file ending in |
| --- | --- |
| **Chip** shows an Apple M-series chip | `AppleSilicon-M-arm64.dmg` |
| **Processor** shows Intel | `Intel-x86_64.dmg` |

Open the DMG and drag **NetScanner** into **Applications**. You can also extract the ZIP for your Mac and move the app into **Applications**. The [v0.14 release](https://github.com/huan5678/NetScanner/releases/tag/v0.14) is signed with Developer ID and notarized by Apple.

> **Upgrading from v0.13 or earlier?** The signing certificate has changed. Quit NetScanner and install the latest release manually once. From v0.13.1 or a later official release, choose **NetScanner → Check for Updates… → Update and Relaunch**.

## First run

1. **Check the site.** The toolbar shows the current site next to the search field. Start with the default site. It also holds your existing data after an upgrade.
2. **Find a device.** In **All Hosts**, check the address range and press Return. Allow Local Network access if macOS prompts you. If you already know the device’s IPv4 address, press **⌘K** to open it directly.
3. **Choose a tool.** Click the SNMP or Modbus count to filter the list. Double-click a row to open the host, or click the pencil at the end of the row to edit its details.

Only use NetScanner on networks you own or have permission to maintain. To change the interface language, open **NetScanner → Settings…** (⌘,) and relaunch the app.

## Field workflows

### Build an engineering report

In **Engineering report**, choose an inspection project, rack or incident. Start with **Executive summary** or **Technical details**, then select and reorder chapters. Use **Branding** to save the layout, logo, cover title, header and footer as a site template. The report uses reference numbers for devices and cables. Revision comparisons use the recorded R1, R2 and later results.

**Review every included image.** Under **Photos**, compare the original with the output, request local OCR suggestions, then draw or remove masks. OCR can miss text, faces and barcodes. Confirm the image after checking the rendered pixels. The app flattens each mask into a new image before embedding it. Check custom text and logos separately. After reviewing the PDF, tick the confirmation and save. Editing the report invalidates the previous preview.

### Trace a physical cable

Choose **Racks and cables** and add a rack. Mount existing assets or enter equipment and patch panels by U position. Set the port face and choose same-number or reversed panel mapping. Click a port to add a connection or inspect a path in either direction. F and R refer to front and rear. Open ends stay visible.

Enter copper or fiber details and export a cable QR label. Look it up in **Asset labels**. Attach a site photo or import a tester PDF or CSV. The record retains the file name and path at the time of import. Imported evidence remains unverified. Review edits under **Changes**.

### Schedule repeat inspections

Create a device list in **Inspections**. In **Scheduled inspections → Templates**, choose a version for PLCs, switches, NAS, Wi-Fi, CCTV or installation work. Save edits as a new version. A schedule keeps its chosen version, device names, addresses and time zone.

Daily, weekly or monthly due dates create local tasks only. NetScanner catches up when the site reopens. Select a task to compare conditions, carry unfinished checks forward or open a new work package. Passed readings, evidence and authorizations are never copied. Review targets in Inspections before running checks.

### Reconstruct an incident

Choose **Incident review** from an alert or capture a window of ±1, 5, 15 or 60 minutes. Select a point or move the shared cursor. Review missing sources, time uncertainty, affected targets and upstream links before adding an assessment. Confirmation requires a note. Events close together may be related without sharing a cause.

Save a local case to freeze the evidence. The PDF and v3 `.nscan` replay replace identifiers with matching numbers and leave case names and free-form notes on this Mac. Open the file in Incident review to recover the cursor and assessment or in Offline replay to play it back. Use v0.41 or later for v3 files.

### Compare Wi-Fi quality with connection events

**Wi-Fi quality** samples the Mac’s current connection every five seconds. Select an existing Ping target to align nearby samples and route changes. Gaps remain blank. The site keeps the latest 4,320 readings. Clear history to remove the site's local Wi-Fi log.

SSID and BSSID recording starts off. Enable it to request macOS location access for network identifiers. Coordinates are never collected. Two consecutive observations with matching SSIDs and different BSSIDs indicate a possible roam. Missing identifiers, a sampling gap or an adapter change prevent this inference. Changes between samples may be missed.

### Triage current alerts

Open **Alert center** to see events from Ping, SNMP, Modbus polling, NTP, TLS and service checks. Click a count to filter, add a note to acknowledge, snooze reminders or close a recovered event. Configure severity, trigger delay and the number of consecutive good readings per source. New events use the new rules. Existing per-device notifications stay available.

The menu bar shows pending attention beside a bell. A verified, recently observed failed parent can suppress duplicate downstream notifications. Uncertain links and critical alerts do not inherit this suppression. Maintenance and snooze reduce notifications while retaining history.

### Check an application response or DNS answer

In **Service health**, choose HTTP or a DNS record type. Set the expected HTTP status or the resolver IP, expected A, AAAA or CNAME and minimum TTL. Enter the latency limit in milliseconds. Mark the VPN state before measuring. Compare success rates for matching conditions and save the selected result under **Diagnostics** in the acceptance report.

Only use an authorized, read-only health endpoint. GET stops at the response headers, never follows redirects and does not use cookies or credentials. URLs cannot include a query or fragment. Paths are stored locally, so keep sensitive data out of them. Missing timing fields stay blank. The optional 60-second interval runs until stopped or the site or policy changes.

### Review an HTTPS certificate

In **TLS certificates**, enter a managed host and optional port, then click **Check certificate**. The app inspects the presented certificate during the handshake and ends the connection without sending an HTTP request. Review SAN, validity and macOS chain trust separately. Trust evaluation uses locally available issuers. The tool never installs certificates.

Reminders use the last observed certificate while the site is open. Set comma-separated day limits and optionally enable system notifications. Recheck after renewal. A new fingerprint starts a new reminder cycle.

### Check the time before comparing events

In **Clock offset**, enter one authorized NTP name or IP and a limit in milliseconds. Measure once or enable **64 s** to repeat until stopped. Measurements use UDP 123 and leave the system clock unchanged. A positive offset means the source is ahead of the Mac. A borderline reading needs another measurement. The estimated uncertainty includes path delay, server precision and reported root dispersion.

Select a sample to review its original limit and sync status. CSV includes the visible history and source names. Site history retains the latest 5,000 readings. Use trusted time sources on your network. This is a diagnostic comparison without NTP authentication.

### Test a register layout offline

Open **Industrial tools → Decode simulator**. Select HEX, DEC or BIN and enter one sample per line. For example, `41C8 0000,25` is a Float32 test in ABCD order. Separate words with spaces. The optional value after the comma is the expected scaled reading. Use `-,` for a gap. CSV files start with `registers,expected`. Compare up to 1,000 samples with an absolute tolerance. Save a case or export a simulation CSV.

For a real polling session, opt in to raw registers in a full engineering replay archive (v2). Open it in the simulator, choose the point and verify the encoding and scale. Old and masked files contain no raw words. The simulator never connects to equipment and cannot submit acceptance evidence.

### Label assets and find them again

Open **Asset labels**, select up to 120 confirmed devices and choose **Issue labels**. Check the printed name and number, sheet dimensions in millimetres and optional logo. Print at actual size, export the full PDF or save one page as PNG. Select **Single label** for an individual image.

The QR code carries a random reference. Use a keyboard-style USB scanner and Return, or load an image containing one code. Lookup uses this Mac’s current site. A change of IP keeps the code valid. Revoking it permanently disables the old label. Issue a new one to replace it.

### Check a device before visiting the site

Choose **Device overview** (⌥⌘D) or open the selected device from **Assets**. Compare recent Ping, SNMP and Modbus readings with their timestamps, see the upstream port and inspect project revisions or photos. This page uses existing observations only. Confirm ambiguous device links in Assets first. When two devices share an address, IP-only observations are withheld.

Control-click a tool to pin it. Collapse sections to keep frequently used hosts in reach.

### Two sites use the same IP address

At Plant 1, `192.168.1.21` belongs to the Line 1 PLC. At Plant 2, it belongs to a power meter. Create a site for each plant in the toolbar. Each site keeps its own address range, port preferences, favorites, known devices, notes, and Modbus labels. Renaming a site preserves its records.

Click the pencil or type `note .21` in the command bar. Enter an alias, location, asset ID, tags, management URL, and notes. You can then find the device by searching for “Line 1” or its asset ID. Clear the alias to show the original hostname again.

**Save edits before switching.** Switching sites stops scans and monitoring in all windows and discards unsaved device edits. Linking a route profile helps NetScanner suggest a site. Applying changes to system routes requires separate confirmation.

<details>
<summary>Device editor and local storage</summary>

![Editing the alias, location, asset ID, management URL, tags, and notes below the row for .21](docs/screenshots/device-editor-en.jpg)

- Device notes stay on this Mac. Host list CSV exports exclude them. Management URLs must use HTTP or HTTPS without embedded credentials and open only when clicked. Keep passwords and tokens out of notes and URLs.
- Within a site, notes follow a device to a new IP if its MAC address stays the same. Without a MAC address, notes are keyed by IP only. NetScanner does not automatically transfer them when a MAC address becomes available.
- SNMP connection settings are scoped to a site and device. NetScanner accesses saved SNMP credentials in macOS Keychain only when the observed MAC matches the device. Legacy entries saved by IP alone remain in place.

</details>

### Set a site policy before working on live equipment

Click the mode beside the site name in the toolbar. Each site remembers its own setting. Existing sites start in **Normal** mode after upgrading.

- **Normal** keeps both write confirmations. Select a row in the Modbus table for a single address, or use **Write Multiple** below the table.
- **Industrial read-only** allows reads, polling, decoding, local templates and reports. It blocks Modbus writes and Wake-on-LAN. **Allow writes…** enables both across the site for five minutes after confirmation. Writes still require confirmation. Restore read-only at any time. Switching sites, quitting or reaching the deadline revokes access.
- **Offline view** shows local data and blocks new device requests. Resume paused monitoring manually after leaving this mode.

Changing policy cancels pending writes. Requests already sent cannot be recalled. The local activity log retains the latest 100 entries per site with time, site ID, action and outcome only. Keep access controls enabled on the devices themselves.

### Plan IPv4 addresses offline

In **IP planning**, enter `192.0.2.0/24` or `192.0.2.0/255.255.255.0`. Ordinary subnets exclude network and broadcast addresses. A /31 keeps both endpoints and a /32 keeps one address. Each page shows up to 256 cells. Enter an IP in Search to jump to that page.

Allocated use counts the union of planned addresses and reservations. Observed use comes from the latest comparable full snapshot. Both use the host address count as denominator. Review stale observations manually. A possible conflict requires different MACs observed at the same time. An unseen address still needs verification. Review the [reservations CSV](docs/address-plan.csv) before replacing the local plan. This does not change DHCP settings.

### Check a dual-stack device

Open **Dual stack** to add one device or manually link IPv4 and IPv6 addresses to an existing asset. Link-local addresses require an interface, such as `fe80::21%en0`. When rotating a temporary address, choose to replace the old address while preserving its history. Snapshot comparisons use confirmed asset IDs rather than hostnames.

After confirming authorization, check one numeric target once or every five seconds. Review replies, latency, the local egress interface and next hop. The local route does not describe the entire hop-by-hop path. A missing route counts as missing evidence. Leaving the view, switching sites or entering offline mode stops sampling. Each site retains up to 10,000 diagnostic readings.

CSV and PDF exports mask addresses and interfaces by default. Opt in to dual-stack diagnostics in **Acceptance report** to show the latest result for each target and statistics across retained readings.

### Review device identity and planned addresses

Open **Assets** to review IPs, MACs, interfaces, timestamps and evidence sources. A unique universally administered MAC can link address changes. Private MACs and ambiguous evidence stay unconfirmed. Link an interface, merge or split assets and undo manual associations. Source notes, favorites, measurements and Keychain keys stay in place.

Import the [expected inventory CSV](docs/expected-assets.csv) using a site name or site ID in column one. Review differences with the latest snapshot before replacing the plan. Incomplete observations can leave an item inconclusive.

### Compare two site visits

After a scan, click **Save snapshot** and give the result a name such as “Before installation”. Save the next result separately. Open **Scan snapshots** and choose two snapshots from the same site. Each row shows both observations side by side. Select a change count to filter, search by name, IP or MAC, then use **Export diff CSV** to export the visible rows. **View history** shows the first and last observations by MAC or IP across saved snapshots.

A unique MAC at a different IP counts as a move. A different MAC at the same IP needs review. If the ranges or checks differ, a scan was stopped, ARP was unavailable or only favorites were checked, unmatched devices are marked uncertain. “Not seen” alone does not establish an outage.

Snapshots are local files in the app’s Application Support folder. They include device names, aliases, addresses, vendors and observed port numbers. They exclude notes, management URLs, service banners and credentials. Treat exports as private inventory data.

### Plan maintenance for a group

Set device type and importance in the device editor. In **Smart groups**, combine tags, location, type, importance, missing asset IDs, issues in the last 24 hours and the active project's inspection status. All selected filters must match. Review the address list before confirming maintenance. Later group changes leave that list intact.

**Mute alerts** keeps sampling and recording events. **Pause monitoring** stops Connection Quality sampling for those addresses and leaves a gap. Pauses take priority during overlapping windows. After the last window ends, fresh observations determine which devices are still down and eligible for a grouped reminder.

### Find out which devices went offline together

Add the gateway, switch, and devices you want to track to **Favorites**, then open **Connection Quality**. Compare the timeline strips to see whether packet loss occurred at the same time. Select a host to inspect latency, jitter, and packet loss.

![Connection Quality compares six hosts, with an unstable core switch and an offline PLC-B](docs/screenshots/quality-en.jpg)

- **Live** samples every 1, 2, or 5 seconds. Export up to 30 minutes of recent samples as CSV.
- **History** aligns devices and default route changes. Select a device to inspect monitored time, outage duration, mean latency and field notes. Hatched intervals indicate missing observations, including pauses, sleep and time away from the app. These intervals count toward neither normal nor offline time.
- **Events** groups outages within five seconds. Expand a group to check each device’s recovery time. A nearby route change alone cannot establish the cause.
- **Monitoring settings** lets you choose important devices for grouped notifications. History works even if notifications are denied. Enable the menu bar to continue monitoring after closing the main window. Quit ends monitoring. With the menu bar disabled, closing the last window still quits the app.
- Monitoring history stays on this Mac, separated by site. Keep 7, 30 (default) or 90 days. Clearing history removes monitoring records and history notes for that site while preserving Favorites and device notes.
- **Trace** compares latency and packet loss at each hop. If later hops and the destination respond normally, one silent hop alone does not establish an outage.
- **Traffic** uses SNMP to show inbound and outbound rates, utilization, and the five-minute peak for each interface. Sample every 2, 5, 10, or 30 seconds and display rates in bps or Bytes/s.
- **Port panel** shows ports mapped by the switch or inferred from unique interface names. Check the source in the inspector and use **Adjust layout** to match the chassis. Layouts are saved locally per site and device. Unmapped interfaces remain in **Table**.
- **Needs attention** highlights link changes, read failures, errors and discards. Counts cover valid increments in the last five minutes. A dash means insufficient data. Event times indicate when NetScanner observed a change.

### Which interface did the service use?

Open **Network Diagnostics** and choose **Edit** or **New list**. Each site stores its own checklists. Set a single IPv4 target, an optional TCP port, an ICMP latency limit and an independent DNS name. No external destination is preconfigured. Offline lists skip the gateway check. Leave DNS blank to avoid using the system resolver.

**Run checks** compares the default route with the selected target. A solid green line identifies a successful TCP connection whose local address matches exactly one interface. A dashed line shows a route estimate. Orange dots indicate insufficient evidence, including ambiguous VPN paths. TCP success confirms connection establishment only. Select a check for timing, criteria and suggestions, or export the current run as CSV. Diagnostics never change routes.

### Trace a switch port

Use **Topology** to link known assets or import a [wiring list](docs/wiring.csv). Columns are site, upstream asset, full port ID, target asset, source, ISO 8601 time and evidence type (`manual`, `verified`, `inferred` or `indirect`). Use asset UUIDs or unique asset numbers. Mark a link verified only when supported by wiring records. Up to 20 changes can be undone.

Select a node or port to inspect its source. Shared ports, indirect links, contradictions and evidence older than 30 days are flagged. Navigate between the map and an existing Traffic panel without starting a new session. New snapshots retain available wiring evidence. Comparison requires two complete snapshots containing that evidence.

### Monitor numeric SNMP values and PoE

After an authorized SNMP Walk, open **Metrics** and select a numeric field from that device. Choose gauge, delta or rate per second, then set scale, offset, unit and an alert threshold. Confirm the read-only scope before starting. System alerts follow Connection Quality notification settings and maintenance windows. Each session retains up to 600 points.

Scalars require a matching numeric type. IF-MIB rows require a unique ifName. Refresh the source when a row cannot be identified. Templates check the observed device model and fields, with manual confirmation if the model ID is unavailable. Credentials are excluded.

**PoE** shows rated power, measured group consumption and port status from the latest Walk using [RFC 3621](https://www.rfc-editor.org/rfc/rfc3621.html). Map independently verified wattage fields for budgets or per-port use. Missing data stays blank. The view has no power controls.

### A meter or PLC reading differs from the display

After reading Holding or Input Registers, click **Compare formats**. Select a starting address in the upper table to compare four byte orders below. In this sample, `CC41 0000` gives **25.5** as a Float32 in **BADC** order. Check the device manual and display to confirm the intended format.

![Four interpretations of the raw data at address 101, with bits 15 through 0 shown below](docs/screenshots/decode-en.jpg)

The comparison freezes the latest successful sample when you open it. It makes no additional connection or write. Switching between zero-based and one-based numbering changes only the displayed manual number. Any polling already in progress continues to record samples.

> **Before writing, verify the device, Unit ID, table, and address.** Writing a coil or holding register can start or stop machinery. NetScanner requires two confirmations, then reads the value back. Writes are disabled during polling.

### Reuse point settings on another meter

In **Modbus → Point templates**, open the source menu to import a [UTF-8 CSV sample](docs/modbus-template.csv) or use the labels on the current device, Unit ID and table. Labels without a saved format inherit the current read format. Use the share menu to save a named template in this site or export a CSV.

Choose the target device and Unit ID. Select a conflict to compare the current and incoming settings side by side. Check **Use template** only for rows you want to replace. Invalid rows are skipped. **Apply** updates local display settings only. **Cancel** discards the preview. Read the matching table and address range to see the values.

CSV v1 uses the exact sample header. Set `base` to 0 or 1. Address 101 with base 1 maps to device address 100. Each row must fit within 0–65535 without overlapping another point. Use `AB` for 16-bit values and `UInt16` with `AB` for bit tables. Files are limited to 2 MB and 10,000 points. Connection details and Unit IDs are excluded. The template CSV and trend history CSV use different formats.

### Compare Modbus points and investigate a gap

On a host, select **Modbus**, enable polling in the inspector and start polling. Open **Points…** to compare up to six points on a shared five-minute timeline. Each row has its own scale and unit. Click a plot or expand **Communication events** and select an event to inspect the same instant across all rows. Connection Quality and route markers use existing site history. A nearby route change alone cannot establish the cause.

Consecutive failures of the same type appear as one event. A successful read after a failure marks recovery. Pausing breaks the series without recording a device failure. The latest column stays blank on failure. The last valid value retains its time and expires after three polling intervals by default (choose two, three or five). Return to the latest sample before saving evidence.

**Export CSV** includes the selected points across the retained session with timestamps, scale, offset, units and events. **Save for report** captures the latest valid readings and event history. Expired readings and historical selections cannot be saved as new evidence. Starting a new poll or performing a single read replaces the session. Export first if you need to keep it.

<details>
<summary>Modbus formats, trends, and scaling</summary>

- Read coils, discrete inputs, holding registers, and input registers. Standard display formats include UInt16, Int16, Hex, UInt32, Int32, and Float32. You can also view device identification and check Unit IDs.
- Compare 32-bit and 64-bit floating-point values, signed integers, and unsigned integers. Each letter represents one byte. The 32-bit orders are ABCD, BADC, CDAB, and DCBA. The 64-bit orders are ABCDEFGH, BADCFEHG, GHEFCDAB, and HGFEDCBA. Incomplete samples are never padded with zeros.
- Address labels belong to a site, device, Unit ID, and table. Readings and charts use **raw value × scale + offset**. The comparison uses the raw data.
- Poll every 250 ms, 500 ms, 1 second, or 5 seconds. Each address retains up to 10,000 samples. CSV exports include both raw and scaled values.

</details>

### Track required checks before leaving a site

Open **Inspections**, create a project and add devices or import the [example CSV](docs/inspection.csv). Use the current site name or site ID in the first column. Review conflicts before adding valid rows. Select required checks per device. Review the exact targets before authorizing read-only latency or service checks. Label and wiring checks require a manual result.

Click a count to filter the matrix. **Open items** includes failures, missing evidence and checks not yet run. Cancel and resume without repeating completed work. A duplicate starts without results or permissions. Open the acceptance report from the project to keep its draft, evidence IDs and criteria together.

### Replay a local engineering archive

In **Offline replay**, choose devices, data sources and a time window. Select snapshots, revisions of the current project and photos individually. Engineering archives include device addresses, names and route text. Redacted copies use device numbers. Photos for a client must be approved in the project and selected again at export. Review units and visible photo content before sharing.

Open a local `.nscan` file to scrub the timeline, play observations and inspect source timestamps and sampling intervals. Gaps remain blank. The viewer does not connect to equipment or restore a site. Limits per file are 64 MB, 120,000 records and 24 MB of photos. The SHA-256 checksum detects corruption. It provides neither encryption nor sender authentication.

### Compare revisions and review site photos

Open **Revisions** in an inspection project. Freeze R1 to preserve checks, criteria, measurement IDs and selected photos. **Reassess** applies a new latency limit or service condition to existing evidence without contacting equipment. A field retest requires fresh measurements or manual results for every selected item. Select a cell to compare measurement and decision times.

**Site photos** accepts JPEG, PNG and HEIC and stores a newly encoded JPEG up to 1600 pixels on its longest side. Source names and location metadata are discarded. Photos are excluded by default. Review visible labels, text and faces before including a photo. A revision PDF uses the frozen work package and only photos selected for that revision.

### Prepare a client acceptance report

Select the site in the toolbar. Save scan snapshots and use **Save for report** on Network Diagnostics, Modbus or Traffic after a check. These copies are stored locally per site. Connection Quality uses the monitoring history available when you open the report. Preview and export use local data without querying devices.

In **Test window**, select the devices, start, end and time zone. The start is included and the end is excluded. The default window covers up to the last recorded hour. Select a row to compare its samples, coverage, packet loss, mean response time and longest consecutive outage with the limits. The PDF uses the same window and lists excluded devices.

- Defaults are at least 100 samples and 95% coverage, with at most 1% packet loss, 30 ms mean latency and 15 seconds of consecutive timeouts. Adjust these to the project requirements.
- A timeout counts as a sample and a loss. Only replies contribute to mean latency. Sleep, pauses, recorded app downtime and unsampled time reduce coverage. An unknown gap stays unclassified. Old totals that straddle the window are excluded and prevent a pass.
- From v0.22, each sample retains its send time, sampling interval and outcome. At one sample per second, allow roughly 31 MB per device for 30 days of samples, plus event history. Actual size varies with activity.

Open **Acceptance report**, choose the before and after snapshots, results and sections, then edit the criteria. A single snapshot is sufficient for an inventory. Missing observations, incomplete comparisons and unfinished manual checks cannot pass. Select a Modbus point and set the limits in its displayed unit.

Preview and PDF labels follow the active app language, including results saved in another language. Project names, device aliases, snapshot names and field notes keep their original text.

Choose **Review redactions** before saving the PDF. IP addresses, MAC addresses and device names are hidden by default. Verify the inspector name, project, custom text, notes and any logo yourself. Do not enter credentials. The report reads no connection secrets from Keychain. Saved source records remain local and unredacted.

## Tools and shortcuts

On a host page, use **⌘1–5** to select Port, SNMP, Modbus, Trace, or Traffic. **⌘Return** runs the selected tool. **⌥⌘I** toggles the inspector. Type the commands below in the **All Hosts** command bar.

| Action | Command or shortcut |
| --- | --- |
| Open a host or edit its notes | `open .21`, `note .21` |
| Monitor connection quality or inspect the route | `ping .21`, `trace .21` |
| View a switch’s SNMP data or interface traffic | `snmp .2`, `traffic .2` |
| Rescan, rescan favorites only, or stop the current task | ⌘R, ⇧⌘R, ⌘. |
| Toggle a favorite or export the host list | ⌘D, ⇧⌘E |

The shorthand `.21` uses the first three octets of the first IPv4 address in the current range. Use a full IP address when working across subnets. Commands such as `ping` and `traffic` start the tool immediately. Use `open` to inspect the host first.

<details>
<summary>Other tools and interpreting results</summary>

- **LAN scans** accept individual IPv4 addresses, ranges, and CIDR blocks, including multiple ranges up to 65,536 addresses per scan. The first completed scan establishes a baseline. Later scans flag new devices. Stopped scans do not update the known-device list.
- **MAC addresses and vendors** are generally visible only on a directly connected subnet. Routed networks and VPNs may lack these details. If all local MAC addresses are missing, check **System Settings → Privacy & Security → Local Network**.
- **Port** supports custom TCP ports and displays service information. UDP checks cover DNS, NTP, NetBIOS, SNMP, SSDP, and mDNS. A missing response does not prove that a port is closed.
- **SNMP Walk** supports v1, v2c, and v3. Set a starting OID, import vendor MIBs, filter results, and export CSV. SNMPv3 supports MD5, SHA-1, SHA-256, and SHA-512 authentication and DES or AES-128 encryption.
- **Local Connections** shows listeners and connections owned by the current user. Ending a process targets only the selected PID and requires confirmation.
- **Local Routes** saves service order, DHCP or manual IP settings, and persistent static routes. Review the proposed changes before macOS asks for administrator authorization.
- **Wake-on-LAN** can wake an enabled device on the same LAN when its MAC is known. NetScanner checks for a response for about 60 seconds.

</details>

## Build from source

Use macOS 14 or later with Xcode or Command Line Tools providing Swift 5.10 or later. For a ready-to-use app, [download a release](https://github.com/huan5678/NetScanner/releases/latest).

```bash
git clone https://github.com/huan5678/NetScanner.git
cd NetScanner
./fetch-oui.sh
./build-app.sh
open build/NetScanner.app
```

`fetch-oui.sh` downloads the IEEE vendor database to `Resources/oui.txt`. You can skip it if you do not need vendor names. The app runs without App Sandbox. The default build produces a Universal app and uses a local signing identity when available, falling back to ad hoc signing.

<details>
<summary>Development, tests, and translations</summary>

- [ScannerCore](Sources/ScannerCore/) contains networking and protocol logic. [NetScanner](Sources/NetScanner/) contains the SwiftUI interface. See the [UI design guide (Traditional Chinese)](DESIGN.md) and [test suite](Tests/ScannerCoreTests/).
- Run `swift test`. Tests use loopback connections, a local SNMP test agent, and a simulated Modbus server. The live network tests `liveUDP` and `liveModbus` are skipped by default. The [QA script](scripts/qa-run.sh) builds a separate app for screenshots.
- Traditional Chinese is the development language. To add a language, copy the [English strings file](Resources/en.lproj/Localizable.strings), translate the values on the right, then update [Info.plist](Info.plist), [SettingsView.swift](Sources/NetScanner/SettingsView.swift), and the [translationsHaveSameKeys test](Tests/ScannerCoreTests/ScannerCoreTests.swift).

</details>

<details>
<summary>Maintainers · Signing, notarization, and packaging</summary>

The [build script](build-app.sh) accepts `universal`, `arm64`, or `x86_64`. Use `--zip` for the updater archive and `--dmg` for the drag-and-drop installer. `--developer-id` signs without submitting to Apple. The legacy `--bridge` option is only for building the v0.13.1 transition release from the [transition source tree](https://github.com/huan5678/NetScanner/tree/v0.13.1) with the updater fix.

The build script checks the project’s Apple Team ID. For initial setup, run the following command and enter the app-specific password at the secure prompt. To use an existing Keychain profile, set `NOTARY_PROFILE` to its name. Keep passwords out of shell arguments, the repository, and release artifacts.

```bash
xcrun notarytool store-credentials NetScanner --apple-id 'your Apple Account email' --team-id YR5U4S48F4
```

The following commands submit the app and disk image to Apple. Run one architecture at a time.

```bash
./build-app.sh arm64 --notarize --zip --dmg
./build-app.sh x86_64 --notarize --zip --dmg
```

The [notarization script](scripts/notarize.sh) attaches and validates tickets. If the wait times out, keep the original artifact and resume with `scripts/notarize.sh build/NetScanner.app SUBMISSION_ID`. For a DMG, substitute the original disk image path. Repackage the stapled app after acceptance. These scripts do not publish a GitHub Release.

</details>
