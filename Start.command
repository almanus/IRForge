#!/bin/bash
# Double-click on a Mac: builds the code database, generates the Xcode project and opens it.
cd "$(dirname "$0")"
chmod +x scripts/mac_build.sh
./scripts/mac_build.sh
echo
read -n 1 -s -r -p "Done. Press any key to close this window."
