#!/bin/sh
# Fills vendor/ from each repo at its pinned commit, only the paths named when a pin names some. A change to vendored
# code is made and pushed in its own repo, then its pin moves here. copy-gravlparty.sh fills vendor/gravlparty from
# ../gravlparty's last commit instead, between pushes.
set -eu
cd "$(dirname "$0")"

# vendor/<name>  repo  commit  [paths]
# gravlparty: its world and RBR's step; sim/src whole until the world builds on its own (its ws.md, Workstream S)
pins='
forms  https://github.com/cornucopia-desktop/forms  b1983e2ec336d366dd36f187c1a932183317241a
unicorn  https://github.com/unicorn-engine/unicorn  8028ec436f2d9376525352dd38ed9ed6b9f6be10
gravlparty  https://github.com/ItsNotPaths/gravlparty  8d7674312e70a4a406f9ed28a1cf9212c3a716b4  sim/build.zig sim/src sim/data sim/rbr sim/libm sim/tests/rbr
'

# unicorn 2.1.4 keeps only x86: the other targets go, each keeping the one header uc.c includes
trim_unicorn() {
	rm -rf vendor/unicorn/bindings vendor/unicorn/docs vendor/unicorn/tests vendor/unicorn/samples
	for target in vendor/unicorn/qemu/target/*/; do
		[ "$target" = vendor/unicorn/qemu/target/i386/ ] || find "$target" -type f ! -name unicorn.h -delete
	done
}

clones=$(mktemp -d)
trap 'rm -rf "$clones"' EXIT

echo "$pins" | while read -r name repo commit paths; do
	[ -n "$name" ] || continue
	git clone -q --bare --filter=blob:none "$repo" "$clones/$name"
	# shellcheck disable=SC2086 # paths split into one argument each
	git -C "$clones/$name" archive -o "$clones/$name.tar" "$commit" $paths
	rm -rf "vendor/$name"
	mkdir -p "vendor/$name"
	tar -x -f "$clones/$name.tar" -C "vendor/$name"
	[ "$name" != unicorn ] || trim_unicorn
	echo "vendor/$name  $commit"
done
