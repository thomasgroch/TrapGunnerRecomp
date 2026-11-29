# Portar outro jogo PS1 (web + RecompLauncher)

`source docs/recomp-aliases.sh` · defina `DISC`, `CUE`, `GAME`.

## 1. Regras
1. Nunca commitar disco, EXE, assets ou código gerado do jogo → `check_no_game_code_committed`.
2. Núcleo próprio MIT + OpenBIOS (licença junto). Jogador fornece o disco.
3. Tokens/segredos: só o dono configura.

## 2. Identificar
1. `disc_serial` → nome do repo/manifest.
2. `disc_list_files`, `disc_find_fmv` (STR/XA = vídeo/áudio streaming).
3. `disc_extract_exe` → EXE para `disasm_at`.

## 3. Núcleo (reutilizar `web/src`)
1. Copiar `web/` inteiro; trocar só nomes/serial.
2. Boot: `iso.findRoot` → `psx.init` → `bootToShell` → `loadExe`.
3. `build_native_test` + `run_native_frames` → `ppm_to_png`: validar imagem antes do web.

## 4. Armadilhas já resolvidas
1. MMIO aceita escrita 8/16/32 bits em **todo** registrador (DICR/DPCR). Sintoma: FMV trava/blocos.
2. Nada de hooks de debug que copiam estado → corrompe WASM.
3. Vídeo encadeado (vários STR) ≠ bug de "Start não pula".
4. Velocidade fixa 59,94 Hz; FPS só controla desenho (`drawEvery`).
5. Áudio web: criar/resumir `AudioContext` no 1º gesto.
6. Desktop: `SDL_QueueAudio` limitado ~100 ms.

## 5. Web
1. `build_wasm` → `serve_web_local` → testar.
2. Recursos: disco via File/IndexedDB, salas `#/sala/ID`, botão copiar link.
3. `deploy_web_cloudflare`.

## 6. Desktop / RecompLauncher
1. `desktop.zig`: args `--disc --game --skip-fmv --fullscreen`; OpenBIOS `@embedFile`.
2. `build_desktop_mac` → `run_desktop_headless` (nunca screenshot da tela real).
3. `build_desktop_windows` (cross, linkar `libSDL2.dll.a`) e `build_desktop_linux`.
4. `recomplauncher.json`: `--game game.toml --disc {input:game}`.

## 7. Release
1. Workflow `release.yml`: matriz linux/windows, zip com SO/DLL SDL, LICENSEs, README.
2. `release_tag X.Y.Z` → `release_watch`.
3. Testar em Linux/Windows reais.
