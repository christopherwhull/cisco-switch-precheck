# Cisco Switch Precheck

Collect a pre-change baseline from one or more Cisco NX-OS and IOS/IOS-XE
switches. Apart from an optional broadcast ping, it is read-only.
The script supports chassis with multiple modules and records switch-wide and
module-specific output.

## Requirements

- Bash
- `ssh`
- SSH key or another non-interactive authentication method
- Network management access to each target switch
- A management workstation, Linux host, or WSL/Git Bash environment that can reach the switches

## Install

Clone the repository on a management workstation:

```bash
git clone https://github.com/christopherwhull/cisco-switch-precheck.git
cd cisco-switch-precheck
chmod 750 cisco-nxos-pre-change.sh
```

Configure SSH for the management workstation first. The script does not store
or prompt for passwords. Confirm that key-based or agent-based SSH works:

```bash
ssh admin@switch1.example.com
```

Exit the switch after confirming access. The script can then be run from the
workstation with the same SSH configuration.

## What the Script Does

The script runs locally on a management workstation or Linux host. It does not
need to be uploaded to or installed on the Cisco switches.

For each target, it:

1. Opens an SSH connection to the NX-OS CLI.
2. Sends `terminal length 0` to disable paged output.
3. Runs a set of read-only `show` commands.
4. Reads `show module` to detect numeric module slots.
5. Runs module-specific status, environment, and diagnostic commands.
6. Broadcast-pings each up VLAN SVI subnet (see Endpoint Tables), then collects
   IP, routing and ARP for every VRF, and the MAC address table.
7. Collects interface UP/DOWN status and error counters.
8. Collects logging locations and SNMP configuration, including community strings
   when returned by NX-OS.
9. Collects filesystem and disk/flash free-space information.
10. Saves each command's output to a text file.
11. Records collection failures in `summary.txt`.
12. Builds the endpoint and trunk MAC tables.
13. Creates a timestamped `.tar.gz` archive when `tar` is available.

## Usage

```bash
chmod 750 cisco-nxos-pre-change.sh
./cisco-nxos-pre-change.sh switch1.example.com switch2.example.com

# Read switch names from a file (one host per line)
./cisco-nxos-pre-change.sh -f switches.txt

# Combine a switch file with additional command-line hosts
./cisco-nxos-pre-change.sh -f switches.txt switch4.example.com

# Specify an SSH username, port, and output directory
./cisco-nxos-pre-change.sh -u admin -p 22 -o /tmp/nxos-baseline \
  switch1.example.com switch2.example.com
```

The switch file accepts blank lines and full-line comments beginning with `#`:

```text
# Core switches
core-sw1.example.com
core-sw2.example.com

# Distribution switches
dist-sw1.example.com
```

The script enables SSH `BatchMode=yes`, so it does not prompt for an SSH
password. Authentication must be available through an SSH agent or configured
key.

## Output

By default, output is written below `/tmp/reports/<timestamp>/`. Use `-o` to
choose another output root.

Options: `-o` output root, `-u` SSH user, `-p` SSH port, `-f` switch file,
`-B` skip the broadcast ping, `-n` skip reverse DNS lookups,
`-c <core>[,<core>]` core switches do the ping and supply ARP, `-C nxos|ios`
core platform.

- One directory per target switch
- `modules/module-<slot>/` for each detected module
- Interface, IP, routing, ARP, and MAC text artifacts
- Logging configuration and SNMP configuration artifacts
- Flash, filesystem, and system-resource text artifacts
- `summary.txt` at the report root
- `command-history.txt` listing every NX-OS command sent
- `collection.log` containing collection progress, status, and output paths
- A timestamped `.tar.gz` archive when `tar` is available

SNMP community and logging configuration may contain sensitive information.
Report directories are created with `umask 027`; protect and restrict access to
the resulting report files and archive.

## Cisco IOS/IOS-XE Switches

Use `cisco-ios-pre-change.sh` for standalone Cisco IOS and IOS-XE switches:

```bash
chmod 750 cisco-ios-pre-change.sh
./cisco-ios-pre-change.sh switch1.example.com switch2.example.com
./cisco-ios-pre-change.sh -f switches.txt
```

Reports default to `/tmp/ios-reports/<timestamp>/`. The script uses the same
switch-file format and writes `summary.txt`, `command-history.txt`, and
`collection.log`.

## Endpoint Tables (ARP, MAC, Hostnames, Ports)

Both pre-change scripts build endpoint tables for each switch with
`cisco-endpoint-table.sh`. Keep that file in the same folder as the scripts.

Before ARP and MAC are collected, each up VLAN SVI subnet gets a broadcast ping
(`ping <subnet broadcast> [vrf X]`, 2 packets, 1 s timeout). This fills the ARP
and MAC tables with hosts that have been quiet. Many hosts ignore broadcast
ICMP (Windows does by default), and some NX-OS releases refuse broadcast
targets. The ping output goes to `broadcast-ping/`. Use `-B` to skip the ping.

Every IP in the ARP table is looked up in reverse DNS from the workstation
(`getent`, `host` or `nslookup`). The results are in `arp-dns.txt`. Use `-n` to
skip the lookups.

Files written in each switch directory:

- `endpoints.txt` / `endpoints.csv` list VLAN, MAC, IP, DNS name, L3 interface
  (SVI), Cisco port, port mode (access/trunk/routed), port description and
  CDP/LLDP neighbor.
- `trunk-macs.txt` / `trunk-macs.csv` list every MAC/device learned on a trunk
  port.

### Core switches do the ARP population

Access switches usually have no VLAN interfaces, so they can't ping their
subnets and have no ARP for their hosts. Name the core switch(es) with `-c`:

```bash
./cisco-ios-pre-change.sh -c core1,core2 -C nxos -f ios-switches.txt
```

Before any switch is collected, each core pings its VLAN subnets (all VRFs),
then its ARP for every VRF is saved in `core-arp/<core>/`. That ARP is merged
into every switch's endpoint table, so a MAC on an access port gets its IP and
DNS name from the core. When cores are given, the target switches don't ping.
`-C` sets the core platform when it differs from the script's (default: same).

The helper runs offline, so it can also rebuild the tables for an older report:
`./cisco-endpoint-table.sh /tmp/reports/<timestamp>/<switch>`

## Compare Before and After Reports

Use the comparison script with two reports from the same switch:

```bash
./cisco-nxos-compare.sh \
  -s switch1.example.com \
  /tmp/reports/20261214-120000 \
  /tmp/reports/20261214-140000
```

For a report directory containing multiple switches, `-s` identifies the switch
directory to compare. It accepts the switch hostname as used in the report
directory.

The comparison creates a timestamped directory with:

- `summary.txt` containing changed, added, and removed file counts
- `comparison.html` for a browser-readable report
- One `diff-*.diff` file for each changed switch artifact

## Command Reference

The browser-friendly command documentation is in
[`docs/cisco-nxos-pre-change.html`](docs/cisco-nxos-pre-change.html).
and [`docs/cisco-ios-pre-change.html`](docs/cisco-ios-pre-change.html).

GitHub Pages:
<https://christopherwhull.github.io/cisco-switch-precheck/>
