#!/bin/bash

echo
echo
echo "---------------------------------------------------------------"
echo "build quickdesk-skill-host + built-in skills (Rust workspace)"
echo "---------------------------------------------------------------"

{
    cd "$(dirname "$0")"
    script_path=$(pwd)
    cd - > /dev/null
} &> /dev/null

old_cd=$(pwd)
cd "$(dirname "$0")"

build_mode=release
arch=arm64

echo
echo
echo "---------------------------------------------------------------"
echo "parse arguments"
echo "---------------------------------------------------------------"

while [ $# -gt 0 ]; do
    case "$(echo "$1" | tr '[:upper:]' '[:lower:]')" in
        debug)   build_mode=debug ;;
        release) build_mode=release ;;
        arm64|arm)      arch=arm64 ;;
        x64|x86_64|intel) arch=x64 ;;
    esac
    shift
done

echo "[*] build mode: $build_mode"
echo "[*] target arch: $arch"
echo

skill_host_dir="$script_path/../quickdesk-skill-host"
output_path="$script_path/../output/$arch"

echo "[*] skill-host workspace dir: $skill_host_dir"
echo "[*] output path: $output_path"

if ! command -v cargo &> /dev/null; then
    echo "[!] error: cargo not found. Please install Rust: https://rustup.rs"
    cd "$old_cd"
    exit 1
fi

cd "$skill_host_dir"
echo "[*] building quickdesk-skill-host workspace..."

# Determine Rust target for cross-compilation
rust_target_flag=""
rust_target_dir=""
if [ "$arch" = "x64" ]; then
    rust_target_flag="--target x86_64-apple-darwin"
    rust_target_dir="x86_64-apple-darwin/"
fi

if [ "$build_mode" = "debug" ]; then
    cargo build $rust_target_flag
    if [ $? -ne 0 ]; then
        echo "[!] cargo build failed"
        cd "$old_cd"
        exit 1
    fi
    cargo_out="$skill_host_dir/target/${rust_target_dir}debug"
    dest_dir="$output_path/Debug"
else
    cargo build --release $rust_target_flag
    if [ $? -ne 0 ]; then
        echo "[!] cargo build failed"
        cd "$old_cd"
        exit 1
    fi
    cargo_out="$skill_host_dir/target/${rust_target_dir}release"
    dest_dir="$output_path/Release"
fi

# copy skill-host binary
mkdir -p "$dest_dir"
cp "$cargo_out/quickdesk-skill-host" "$dest_dir/"
echo "[*] copied quickdesk-skill-host to $dest_dir"

# copy skill binaries and SKILL.md into per-skill subdirectories
skills_src="$skill_host_dir/skills"
for skill in sys-info file-ops shell-runner; do
    mkdir -p "$dest_dir/skills/$skill"
    cp "$cargo_out/$skill" "$dest_dir/skills/$skill/"
    cp "$skills_src/$skill/SKILL.md" "$dest_dir/skills/$skill/"
    echo "[*] copied $skill/$skill + SKILL.md"
done

# Accessibility tree helper uses macOS ApplicationServices directly.
swift_arch="$arch"
if [ "$arch" = "x64" ]; then
    swift_arch=x86_64
fi
ax_dest="$dest_dir/skills/ax-tree"
mkdir -p "$ax_dest" || exit 1
xcrun swiftc -target "$swift_arch-apple-macosx12.0" -O \
    "$skills_src/ax-tree/main.swift" -o "$ax_dest/ax-tree" || exit 1
cp "$skills_src/ax-tree/SKILL.md" "$ax_dest/" || exit 1
echo "[*] built ax-tree/ax-tree + SKILL.md"

echo
echo
echo "---------------------------------------------------------------"
echo "[*] quickdesk-skill-host build finished!"
echo "---------------------------------------------------------------"

cd "$old_cd"
exit 0
