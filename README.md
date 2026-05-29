# 🧹 wazuh-log-cleanup

Interactive Bash script to safely clean up old Wazuh logs. Works on two layers simultaneously: log files on disk under `/var/ossec/logs` and OpenSearch indices that power the dashboard, keeping both in sync with your chosen retention period.

---

## What it does

**Block 1 — Disk (`/var/ossec/logs`)**
- Finds files older than the configured retention period
- Shows how many files were found and how much space they occupy before touching anything
- Lets you choose between deleting directly or compressing into a `.tar.gz` backup first
- Backups are stored in `/var/ossec/logs/backups/` with a timestamp, in a separate directory so they are never picked up in future runs

**Block 2 — OpenSearch (dashboard)**
- Connects to the indexer at `https://localhost:9200`
- Lists all `wazuh-alerts-*` indices older than the cutoff date
- Deletes them in bulk after explicit confirmation
- If the connection fails, this block is skipped without interrupting the rest

---

## Requirements

- Wazuh Manager installed (tested on Wazuh 4.x on Ubuntu 22.04 / 24.04)
- Bash 4.0 or higher
- Must be run as `root`
- Dependencies: `curl`, `find`, `tar`, `du`, `date`, `grep`, `python3` — all present by default on Ubuntu

---

## Usage

```bash
# 1. Clone the repository
git clone https://github.com/Adrian-Lopez-Olaria/wazuh-log-cleanup.git
cd wazuh-log-cleanup

# 2. Make it executable
chmod +x scripts/limpiador-logs.sh

# 3. Run as root
sudo bash scripts/limpiador-logs.sh
```

> If you transferred the file from Windows via SCP, strip the `\r` characters before running:
> ```bash
> sed -i 's/\r//' scripts/limpiador-logs.sh
> ```

---

## Interactive flow

The script walks you through each step:

```
Days of retention to keep [default: 180]:

Mode [1/0]:
  [1] Delete disk files directly
  [0] Compress into backup first, then delete

OpenSearch credentials:
  Username [default: admin]:
  Password: ********
```

Before any destructive operation, it displays a summary and asks for explicit confirmation with `[s/N]`.

---

## Protected logs

The following files are **never deleted**, regardless of their age, as they are active Wazuh process logs:

| File | Description |
|---|---|
| `cluster.log` | Active cluster log |
| `ossec.log` | Main manager log |
| `api.log` | REST API log |
| `integrations.log` | External integrations log |
| `wazuh-modulesd.log` | Module daemon log |

---

## Configuration

The main parameters are defined at the top of the script and are easy to adjust:

```bash
readonly LOG_DIR="/var/ossec/logs"              # Log directory
readonly INDEXER_HOST="https://localhost:9200"  # Indexer endpoint
readonly MIN_DAYS=30                            # Minimum allowed retention
readonly DEFAULT_DAYS=180                       # Default retention value
readonly BACKUP_DIR="/var/ossec/logs/backups"   # Backup destination
```

---

## Security notes

- The OpenSearch password is entered interactively and hidden (`read -rsp`) — it never appears on screen or in the bash history
- It is wiped from memory when the script exits via `trap`
- TLS verification uses `-sk` (skip) because Wazuh ships with self-signed certificates by default; adjust this if you have valid certificates in your environment
- The script requires `root` to access `/var/ossec/logs` — only use it in direct administration sessions

---

## Repository structure

```
wazuh-log-cleanup/
├── scripts/
│   └── limpiador-logs.sh   # Main script
└── README.md
```

---

## Compatibility

| Wazuh | Ubuntu | Status |
|---|---|---|
| 4.x | 22.04 LTS | ✅ Tested |
| 4.x | 24.04 LTS | ✅ Tested |

---

## Disclaimer

This script deletes data permanently. Before running it, make sure you know what you're doing, have a backup, and have verified that your retention policy fits your environment.

I'm not responsible for any data loss or issues caused by using this. It works well on my setup, but every environment is different — test it before you trust it in production.

---

## License

MIT — use it, modify it, share it freely.
