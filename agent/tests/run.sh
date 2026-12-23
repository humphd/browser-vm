#!/bin/sh
# Only one user exists in there, so switching from root to sreehari is not covered.
# usage: tests/run.sh path/to/deskd. Needs no root: everything happens in new namespaces.
here=$(cd "$(dirname "$0")" && pwd)
exec unshare --user --map-root-user --mount --pid --fork --mount-proc sh -ec '
	mount -t tmpfs tmpfs /run
	mkdir /run/etc /run/etc/applications
	cp "$1" /run/deskd
	mount -t tmpfs -o mode=1777 tmpfs /tmp
	cat > /run/etc/applications/echoer.desktop <<-D
		[Desktop Entry]
		Name=Echoer
		Comment=Says one thing
		Exec=sh -c "echo last words; exit 5"
	D
	printf "[Desktop Entry]\nName=Sleeper\nExec=sleep 98765\n" > /run/etc/applications/sleeper.desktop
	printf "sreehari:x:0:0::/:/bin/sh\n" > /run/etc/passwd
	printf "root:x:0:\nsreehari:x:1000:\n" > /run/etc/group
	mount --bind /run/etc /etc
	export PATH=/usr/bin:/bin
	exec python3 -I "$2" /run/deskd
' sh "$1" "$here/session.py"
