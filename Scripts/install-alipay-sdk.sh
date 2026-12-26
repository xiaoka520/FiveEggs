#!/bin/bash
# Run once from any directory before building the iOS target. Alipay SDK 15.8.30.
set -euo pipefail
cd "$(dirname "$0")/.."
archive="$(mktemp -t fiveeggs-alipay)"
trap 'rm -f "$archive"' EXIT
curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
  https://mdn.alipayobjects.com/mobilecashier_res/afts/file/lEoLQ64WOGAAAAAAAAAAAAAADnW6AQBr -o "$archive"
echo "9391ce3555c86321d19a67eaf6b8a04702582476a90e19e3b75e141a33d98e70  $archive" | shasum -a 256 -c -
mkdir -p Vendor
unzip -qn "$archive" 'AlipaySDK.xcframework/*' -d Vendor
unzip -qn "$archive" 'AlipaySDK.bundle/*' -d FiveEggs/Resources
