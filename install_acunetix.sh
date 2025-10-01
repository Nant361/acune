#!/bin/bash
set -euo pipefail

LINUX_USER="acunetix"
PRODUCT_NAME="acunetix"
SERVICE_NAME="acunetix"
SOURCE_DATA_DIR=""
ENABLE_SERVICE=1
START_SERVICE=0
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() {
  cat <<USAGE
Usage: $0 [options]

Options:
  --source <dir>    Directory containing the .${PRODUCT_NAME} payload to install (defaults to "\$SCRIPT_DIR/.${PRODUCT_NAME}").
  --user <name>     Linux user that owns and runs Acunetix (default: ${LINUX_USER}).
  --product <name>  Product folder name under the user home (default: ${PRODUCT_NAME}).
  --service <name>  systemd service name to provision (default: ${SERVICE_NAME}).
  --no-enable       Do not enable the systemd service on install.
  --start           Start the service immediately after installation.
  -h, --help        Show this help message.
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --source)
      [[ $# -lt 2 ]] && { echo "Missing value for --source" >&2; exit 1; }
      SOURCE_DATA_DIR="$2"
      shift 2
      ;;
    --user)
      [[ $# -lt 2 ]] && { echo "Missing value for --user" >&2; exit 1; }
      LINUX_USER="$2"
      shift 2
      ;;
    --product)
      [[ $# -lt 2 ]] && { echo "Missing value for --product" >&2; exit 1; }
      PRODUCT_NAME="$2"
      shift 2
      ;;
    --service)
      [[ $# -lt 2 ]] && { echo "Missing value for --service" >&2; exit 1; }
      SERVICE_NAME="$2"
      shift 2
      ;;
    --no-enable)
      ENABLE_SERVICE=0
      shift
      ;;
    --start)
      START_SERVICE=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage
      exit 1
      ;;
  esac
done

SOURCE_DATA_DIR=${SOURCE_DATA_DIR:-"$SCRIPT_DIR/.${PRODUCT_NAME}"}

if [[ $EUID -ne 0 ]]; then
  echo "Please run as root." >&2
  exit 1
fi

if [[ ! -d "$SOURCE_DATA_DIR" ]]; then
  echo "Source payload not found at $SOURCE_DATA_DIR" >&2
  exit 1
fi

if ! id -u "$LINUX_USER" >/dev/null 2>&1; then
  echo "Creating Linux user $LINUX_USER"
  useradd --create-home --shell /bin/bash "$LINUX_USER"
fi

home_dir=$(getent passwd "$LINUX_USER" | cut -d: -f6)
if [[ -z "$home_dir" ]]; then
  echo "Failed to resolve home directory for $LINUX_USER" >&2
  exit 1
fi

target_dir="$home_dir/.${PRODUCT_NAME}"

if [[ "$SOURCE_DATA_DIR" != "$target_dir" ]]; then
  if [[ -d "$target_dir" ]]; then
    timestamp=$(date +%Y%m%d%H%M%S)
    backup_dir="${target_dir}.backup.${timestamp}"
    echo "Existing installation detected. Moving it to $backup_dir"
    mv "$target_dir" "$backup_dir"
  fi
  mkdir -p "$target_dir"
  if command -v rsync >/dev/null 2>&1; then
    echo "Copying application data using rsync..."
    rsync -a "$SOURCE_DATA_DIR"/ "$target_dir"/
  else
    echo "rsync not available; copying application data using cp -a..."
    cp -a "$SOURCE_DATA_DIR"/. "$target_dir"/
  fi
else
  [[ -d "$target_dir" ]] || mkdir -p "$target_dir"
  echo "Source directory matches target; keeping existing data in $target_dir"
fi

chown -R "$LINUX_USER:$LINUX_USER" "$target_dir"

for script in start.sh uninstall.sh change_credentials.sh; do
  if [[ -f "$target_dir/$script" ]]; then
    chmod +x "$target_dir/$script"
  fi
done

# Pick the newest v_* build to keep helper scripts up to date.
version_dir=$(find "$target_dir" -maxdepth 1 -mindepth 1 -type d -name 'v_*' | sort -V | tail -n 1 || true)
if [[ -z "$version_dir" ]]; then
  echo "Could not detect a v_* directory inside $target_dir" >&2
  exit 1
fi
version_name=$(basename "$version_dir")

recorder_path="/usr/bin/${PRODUCT_NAME}-login-recorder"
editor_path="/usr/bin/${PRODUCT_NAME}-login-editor"

cat > "$recorder_path" <<RECORDER
#!/bin/bash
echo Acunetix Login Sequence Recorder
$target_dir/$version_name/scanner/node lsr wizard "" > /dev/null 2>&1
RECORDER
chmod +x "$recorder_path"

cat > "$editor_path" <<EDITOR
#!/bin/bash
echo Acunetix Login Sequence Editor
$target_dir/$version_name/scanner/node lsr standalone "" > /dev/null 2>&1
EDITOR
chmod +x "$editor_path"

service_file="/etc/systemd/system/${SERVICE_NAME}.service"
cat > "$service_file" <<SERVICE
[Unit]
Description=Acunetix Service
After=network.target

[Service]
Type=simple
Restart=always
RestartSec=20
User=$LINUX_USER
ExecStart=$target_dir/start.sh

[Install]
WantedBy=multi-user.target
SERVICE
chmod 644 "$service_file"

have_systemctl=0
if command -v systemctl >/dev/null 2>&1; then
  have_systemctl=1
  systemctl daemon-reload
  if [[ $ENABLE_SERVICE -eq 1 ]]; then
    systemctl enable "$SERVICE_NAME.service"
  fi
  if [[ $START_SERVICE -eq 1 ]]; then
    systemctl start "$SERVICE_NAME.service"
  fi
else
  echo "systemctl not available; skipping service registration." >&2
fi

if [[ $have_systemctl -eq 1 ]]; then
  if [[ $ENABLE_SERVICE -eq 1 ]]; then
    echo "Service enabled: $SERVICE_NAME.service"
  else
    echo "Service not enabled. Run 'systemctl enable $SERVICE_NAME.service' when ready."
  fi
  if [[ $START_SERVICE -eq 1 ]]; then
    echo "Service started. Check status with 'systemctl status $SERVICE_NAME.service'."
  else
    echo "Start the service manually with: systemctl start $SERVICE_NAME.service"
  fi
else
  echo "Configure the service manually if needed." >&2
fi

echo
echo "Acunetix installation assets are available at $target_dir"
echo "Installation complete."
