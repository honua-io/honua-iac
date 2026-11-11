# Appended after shared/install-docker.sh, which defines apt_retry and sets strict mode.
apt_retry install -y git rsync python3 python3-venv unzip jq libfontconfig1 fonts-dejavu-core libatomic1 xmlstarlet skopeo clang zlib1g-dev
# The installer goes to a private temp file and is removed: a root-owned installer left in /tmp
# at boot made remote-run's later pinned-SDK installs (as ubuntu) fail with curl error 23.
dotnet_installer=$(mktemp)
curl -fsSL --retry 5 --retry-all-errors https://dot.net/v1/dotnet-install.sh -o "$dotnet_installer"
chmod 0755 "$dotnet_installer"
sudo -u ubuntu bash "$dotnet_installer" --channel 10.0 --install-dir /home/ubuntu/.dotnet
# SDKs pinned with rollForward=disable in repos the lanes build here. remote-run installs only a
# root global.json pin on demand, so nested pins (honua-console's web project) must be preinstalled.
for pinned_sdk in 10.0.402 10.0.403; do
  sudo -u ubuntu bash "$dotnet_installer" --version "$pinned_sdk" --install-dir /home/ubuntu/.dotnet
done
rm -f "$dotnet_installer"
echo 'export PATH=/home/ubuntu/.dotnet:$PATH DOTNET_ROOT=/home/ubuntu/.dotnet DOTNET_CLI_TELEMETRY_OPTOUT=1' > /etc/profile.d/dotnet.sh
curl -fsSL --retry 5 --retry-all-errors https://deb.nodesource.com/setup_22.x | bash -
apt_retry install -y nodejs
# System libraries for Playwright Chromium (honua-console browser tests; libatk and friends were
# missing). Pinned to the version honua-console's e2e/playwright/package.json uses.
npx --yes playwright@1.65.0 install-deps chromium || echo "warning: Playwright Chromium dependencies not installed; browser tests will fail on this host" >&2
