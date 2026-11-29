# Aliases para portar outro jogo PS1 para web (WASM) + desktop (RecompLauncher).
# Uso: source docs/recomp-aliases.sh   (rode a partir da raiz do repo)
# Variáveis: DISC=caminho/jogo.bin  CUE=caminho/jogo.cue  GAME=Nome_Do_Jogo

export GAME="${GAME:-MyGame_Recompiled}"
export WEB_DIR="${WEB_DIR:-web}"
export SDL_VERSION="${SDL_VERSION:-2.30.9}"
export SCRATCH="${SCRATCH:-${TMPDIR:-/tmp}/recomp-scratch}"
mkdir -p "$SCRATCH"

# --- Disco / identificação ---------------------------------------------
disc_serial()        { strings -n 8 "${1:-$DISC}" | grep -m1 -Eo 'S[LC][UEP]S[_-][0-9]{3}\.?[0-9]{2}'; }
disc_list_files()    { 7z l "${1:-$DISC}" 2>/dev/null || isoinfo -l -i "${1:-$DISC}"; }
disc_extract_exe()   { 7z e -o"$SCRATCH/iso" "${1:-$DISC}" "$(disc_serial "$1" | tr - _)*" SYSTEM.CNF -y; }
disc_find_fmv()      { disc_list_files "$1" | grep -Ei '\.(str|xa)$'; }

# --- Build --------------------------------------------------------------
build_wasm()         { (cd "$WEB_DIR" && zig build wasm "$@"); }
build_native_test()  { (cd "$WEB_DIR" && zig build -Doptimize=ReleaseFast "$@"); }
build_desktop_mac()  { (cd "$WEB_DIR" && zig build desktop -Doptimize=ReleaseFast \
                        -Dsdl-include="$(brew --prefix sdl2)/include/SDL2" -Dsdl-lib="$(brew --prefix sdl2)/lib" "$@"); }
build_desktop_linux(){ (cd "$WEB_DIR" && zig build desktop -Doptimize=ReleaseFast \
                        -Dsdl-include=/usr/include/SDL2 -Dsdl-lib=/usr/lib/x86_64-linux-gnu "$@"); }
fetch_sdl_mingw()    { curl -fsSL "https://github.com/libsdl-org/SDL/releases/download/release-$SDL_VERSION/SDL2-devel-$SDL_VERSION-mingw.tar.gz" \
                        | tar xz -C "$SCRATCH"; }
build_desktop_windows(){ local sdk="$SCRATCH/SDL2-$SDL_VERSION/x86_64-w64-mingw32"; [ -d "$sdk" ] || fetch_sdl_mingw
                        (cd "$WEB_DIR" && zig build desktop -Doptimize=ReleaseFast -Dtarget=x86_64-windows-gnu \
                        -Dsdl-include="$sdk/include/SDL2" -Dsdl-lib="$sdk/lib" "$@") && file "$WEB_DIR/zig-out/bin/$GAME.exe"; }

# --- Rodar / testar -----------------------------------------------------
run_desktop()        { "$WEB_DIR/zig-out/bin/$GAME" --disc "${1:-$CUE}" "${@:2}"; }
run_desktop_headless(){ SDL_VIDEODRIVER=dummy SDL_AUDIODRIVER=dummy run_desktop "$@"; }   # nunca captura tela real
run_native_frames()  { FMV=1 "$WEB_DIR/zig-out/bin/psxweb-native" "$WEB_DIR/www/openbios.bin" "${1:-$DISC}" \
                        "$SCRATCH/iso/$(ls "$SCRATCH/iso" | grep -m1 -E '^S[LC]')" "${2:-3000}" "$SCRATCH/frame.ppm" "${@:3}"; }  # extra: frame:mascara
run_wasm_in_node()   { node "$SCRATCH/wasmrun.mjs" "$WEB_DIR/www/psxcore.wasm" "${1:-$DISC}" "${2:-3000}"; }
serve_web_local()    { (cd "$WEB_DIR/www" && python3 -m http.server "${1:-8765}"); }
ppm_to_png()         { sips -s format png "${1:-$SCRATCH/frame.ppm}" --out "${1%.ppm}.png" >/dev/null 2>&1 \
                        || convert "$1" "${1%.ppm}.png"; }

# --- Engenharia reversa -------------------------------------------------
disasm_at()          { python3 "$SCRATCH/dis.py" "$SCRATCH/iso/$(ls "$SCRATCH/iso" | grep -m1 -E '^S[LC]')" "$1" "${2:-64}"; }
grep_mmio_writes()   { grep -nE '1F80(10F[0-7]|18|1C)' "$@"; }   # DMA/DICR, CD-ROM, SPU

# --- Deploy / release ---------------------------------------------------
deploy_web_cloudflare(){ npx wrangler pages deploy "$WEB_DIR/www" --project-name "${1:-$(echo "$GAME" | tr 'A-Z_' 'a-z-')}"; }
# Publica tudo: push, tag vX.Y.Z (dispara release.yml) e acompanha o CI.  Uso: release_publish 1.2.0
release_publish()    { [ -n "$1" ] || { echo "uso: release_publish X.Y.Z"; return 1; }
                        [ -z "$(git status --porcelain --ignore-submodules)" ] || { echo "⚠️  há mudanças não commitadas"; return 1; }
                        git push && git tag -a "v$1" -m "v$1" && git push origin "v$1" && sleep 5 \
                        && gh run watch --exit-status "$(gh run list -w release.yml -L1 --json databaseId -q '.[0].databaseId')" \
                        && gh release view "v$1" --json url,assets -q '.url, .assets[].name'; }
check_no_game_code_committed(){ git ls-files | grep -Ei '\.(bin|iso|cue|img|str|xa)$|generated|recomp_.*\.c$' \
                        && echo "⚠️  remova antes de publicar" || echo "✅ limpo"; }
