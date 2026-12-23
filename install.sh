#!/bin/bash

set -o nounset -o pipefail -o errexit

SCRIPT_DIR=$(realpath "$0" | xargs dirname)

DESTDIR=${TEXHELP_DESTDIR-$(realpath .)/.texhelp}
DOTDIR=$DESTDIR/dot

if [ -e "$DESTDIR" ]; then
    if [ -n "${TEXHELP_FORCE-}" ]; then
        unset TEXHELP_FORCE
        echo 1>&2 "removing existing DESTDIR: $DESTDIR"
        rm -rf "$DESTDIR"
    else
        echo 1>&2 "DESTDIR already exists: $DESTDIR"
        exit 1
    fi
fi

if [ -e "$DOTDIR" ]; then
    echo 1>&2 "DOTDIR already exists: $DOTDIR"
    exit 1
fi

TMP=$(mktemp -d)
trap 'rm -rf $TMP' EXIT

TEXHELP_MIRROR=${TEXHELP_MIRROR-https://mirror.ctan.org}
if [[ -z "$TEXHELP_MIRROR" ]]; then
    echo 1>&2 "checking mirrors..."
    "$SCRIPT_DIR/choose-mirror.pl" --max 0 --protocol https --format ndjson >"$TMP/mirrors.raw"

    grep -v "^Warning:" <"$TMP/mirrors.raw" >"$TMP/mirrors.json"

    if ! jq . "$TMP/mirrors.json" >/dev/null; then
        cat "$TMP/mirrors.json"
        exit 1
    fi

    i=0
    export TEXHELP_DESTDIR TEXHELP_FORCE
    while true; do
        jq --slurp --exit-status ".[$i]" "$TMP/mirrors.json" >"$TMP/mirror.json"
        i=$((i+1))
        if [[ $(jq -r '.status' "$TMP/mirror.json") != "ok" ]]; then
            continue
        fi
        if [[ $(jq -r '.latency_ms' "$TMP/mirror.json") = "0" ]]; then
            continue
        fi
        HOST=$(jq -r '.host' "$TMP/mirror.json")
        if grep -cq --file="$SCRIPT_DIR/mirror.rejectlist" <<< "$HOST"; then
            echo 1>&2 "rejecting mirror: $HOST"
            continue
        fi
        if env TEXHELP_MIRROR="$(jq -r '.urls[0]' "$TMP/mirror.json" | sed 's,/$,,')" "$SCRIPT_DIR/install.sh"; then
            exit 0
        fi
        rm -rf "$DESTDIR"
        echo 1>&2 "trying next mirror..."
    done
    exit 1
fi
echo 1>&2 "using mirror: $TEXHELP_MIRROR"

if [ -z "${TEXHELP_HISTORIC_MIRROR-}" ]; then
    # https://tug.org/historic/
    HISTORIC_MIRRORs=()
    HISTORIC_MIRRORs+=("https://ftp.math.utah.edu/pub/tex")
    #HISTORIC_MIRRORs+=("https://texlive.info")
    HISTORIC_MIRRORs+=("https://ftp.tu-chemnitz.de/pub/tug")
    HISTORIC_MIRRORs+=("https://pi.kwarc.info")
    TEXHELP_HISTORIC_MIRROR=${HISTORIC_MIRRORs[ $RANDOM % ${#HISTORIC_MIRRORs[@]} ]}
fi
echo 1>&2 "using historic mirror: $TEXHELP_HISTORIC_MIRROR"

export FETCH_MANIFEST="$TMP/texlive.json"
cp "$SCRIPT_DIR/texlive.json" "$FETCH_MANIFEST"
sed -i 's,https://mirror.ctan.org,'"$TEXHELP_MIRROR"',' "$FETCH_MANIFEST"
sed -i 's,ftp://tug.org,'"$TEXHELP_HISTORIC_MIRROR"',' "$FETCH_MANIFEST"

YEAR=${TEXHELP_YEAR-2026}
TARBALL=tl$YEAR.tar.gz
"$SCRIPT_DIR/fetch" --log=info --root="$SCRIPT_DIR" download --timeout=60 --update "$TARBALL" >/dev/null

tar xf "$SCRIPT_DIR/$TARBALL" -C "$TMP" --strip-components=1

cd "$TMP"

PROFILE_TEMPLATE="$SCRIPT_DIR/texlive.profile"
PROFILE=$(basename "$PROFILE_TEMPLATE")

cat "$PROFILE_TEMPLATE"  \
    | sed 's,%DESTDIR%,'"$DESTDIR"',' \
    | sed 's,%DOTDIR%,'"$DOTDIR"',' \
    | sed 's,%YEAR%,'"$YEAR"',' \
    | tee "$PROFILE"

PLATFORM=$(./install-tl -print-platform)

ARGS=()
ARGS+=("-profile=$PROFILE")
ARGS+=(-strict -no-continue)

if [ -z "${TEXHELP_REPOSITORY-}" ]; then
    TEXHELP_REPOSITORY="$TEXHELP_MIRROR/systems/texlive/tlnet"
fi
echo 1>&2 "using repository: $TEXHELP_REPOSITORY"

ARGS+=("-repository=$TEXHELP_REPOSITORY")
env \
    -u TEXHELP_HISTORIC_MIRROR \
    -u TEXHELP_REPOSITORY \
    -u TEXHELP_MIRROR \
    -u TEXHELP_DESTDIR \
    -u TEXHELP_FORCE \
    -u TEXHELP_YEAR \
    -u LS_COLORS \
    -u FETCH_MANIFEST \
    ./install-tl "${ARGS[@]}"

cat <<EOF > "$DESTDIR/$YEAR/.env"
PATH=$DESTDIR/bin:$DESTDIR/$YEAR/bin/$PLATFORM:\${PATH-}
MANPATH=$DESTDIR/$YEAR/texmf-dist/doc/man:\${MANPATH-}
INFOPATH=$DESTDIR/$YEAR/texmf-dist/doc/info:\${INFOPATH-}
EOF

cat <<EOF >> "$DESTDIR/$YEAR/texmf.cnf"

max_print_line=1048576
EOF

cat <<EOF > "$DESTDIR/activate"
#!/bin/sh
set -a
YEAR=\${YEAR-$YEAR}
. "$DESTDIR/\$YEAR/.env"
set +a
if [ -n "\${PS1-}" ]; then
    export PS1="(tl\$YEAR) \$PS1"
fi
export TEXHELP_ROOT="$DESTDIR"
EOF
chmod +x "$DESTDIR/activate"
echo 1>&2 "activation script: $DESTDIR/activate"

mkdir -p "$DESTDIR/bin"
cp "$SCRIPT_DIR/texhelp" "$DESTDIR/bin"

"$SCRIPT_DIR/latexmk.sh" "$DESTDIR"
