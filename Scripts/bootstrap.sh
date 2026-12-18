set -euo pipefail
mkdir -p .tools
if [[ "$(uname -s)" == Linux ]]; then
    (
        cd .tools
        fetch() {
            if [[ ! -f "$1" ]]; then curl --retry 2 -fsSL "$2" -o "$1"; fi
            echo "$3  $1" | sha256sum -c -
        }
        if ! swift --version 2>/dev/null | grep -q 'Swift version 6.2 '; then
            fetch swift.tar.gz https://download.swift.org/swift-6.2-release/ubuntu2404/swift-6.2-RELEASE/swift-6.2-RELEASE-ubuntu24.04.tar.gz 8e3d63a3371caad495e694414b9b9a22c5f68c6473077406c7296472a41bc077
            tar xzf swift.tar.gz --strip-components=1
        fi
        if ! swift package --version 2>/dev/null; then
            fetch xml.deb https://deb.debian.org/debian/pool/main/libx/libxml2/libxml2_2.12.7+dfsg+really2.9.14-2.1+deb13u3_amd64.deb e0c6b63ce4602a036a526f60fe5e6c1586710688058d98fc1001b9b3147b7efd
            dpkg-deb -x xml.deb .
        fi
        for package in zlib1g-dev libsqlite3-dev; do
            if ! dpkg-query -W -f='${Status}' "$package" 2>/dev/null | grep -q installed; then
                if ! compgen -G "${package}_*.deb" >/dev/null; then apt-get download "$package"; fi
                dpkg-deb -x "${package}_"*.deb .
            fi
        done
    )
fi
swift --version | grep 'Swift version 6.2 '
swift-format --version | grep '^6.2.0$'
swift package resolve --force-resolved-versions
python3 Scripts/overview.py
