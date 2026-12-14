# Cisco Switch Precheck

Collect a read-only pre-change baseline from one or more Cisco NX-OS switches.
The script supports chassis with multiple modules and records switch-wide and
module-specific output.

## Requirements

- Bash
- `ssh`
- SSH key or another non-interactive authentication method
- Network management access to each target switch

## Usage

```bash
chmod 750 cisco-nxos-pre-change.sh
./cisco-nxos-pre-change.sh switch1.example.com switch2.example.com

# Specify an SSH username, port, and output directory
./cisco-nxos-pre-change.sh -u admin -p 22 -o /tmp/nxos-baseline \
  switch1.example.com switch2.example.com
```

The script enables SSH `BatchMode=yes`, so it does not prompt for an SSH
password. Authentication must be available through an SSH agent or configured
key.

## Output

Output is written below `./nxos-pre-change/<timestamp>/` by default:

- One directory per target switch
- `modules/module-<slot>/` for each detected module
- `summary.txt` at the report root
- A timestamped `.tar.gz` archive when `tar` is available

## Command Reference

The browser-friendly command documentation is in
[`docs/cisco-nxos-pre-change.html`](docs/cisco-nxos-pre-change.html).

GitHub Pages:
<https://christopherwhull.github.io/cisco-switch-precheck/cisco-nxos-pre-change.html>
