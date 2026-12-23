# Appended after shared/install-docker.sh, which defines apt_retry and sets strict mode.
apt_retry install -y git rsync python3 python3-venv unzip jq libfontconfig1 fonts-dejavu-core libatomic1 xmlstarlet skopeo clang zlib1g-dev
sudo -u ubuntu /usr/local/bin/ensure-dotnet-sdk 10.0.404 /home/ubuntu/.dotnet
sudo -u ubuntu /usr/local/bin/ensure-dotnet-sdk 11.0.100 /home/ubuntu/.dotnet
echo 'export PATH=/home/ubuntu/.dotnet:$PATH DOTNET_ROOT=/home/ubuntu/.dotnet DOTNET_CLI_TELEMETRY_OPTOUT=1' > /etc/profile.d/dotnet.sh
curl -fsSL --retry 5 --retry-all-errors https://deb.nodesource.com/setup_22.x | bash -
apt_retry install -y nodejs
# Chromium for browser tests: system libraries, the build Playwright 1.66.0 looks up, and `chromium` on PATH.
# Ubuntu 24.04 blocks Chromium's user-namespace sandbox. A download failure must not stop provisioning.
install_chromium() {
  sudo -u ubuntu -H npx -y playwright@1.66.0 install --with-deps chromium &&
    printf '#!/bin/sh\nexec %s --no-sandbox "$@"\n' /home/ubuntu/.cache/ms-playwright/chromium-*/chrome-linux64/chrome > /usr/local/bin/chromium &&
    chmod 755 /usr/local/bin/chromium
}
for attempt in 1 2 3; do install_chromium && break; sleep 20; done
