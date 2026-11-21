
# Role web: a TypeScript/Node web project
- Node comes with the image (`node`, `npm`, `npx`, and pnpm or yarn through `corepack`, e.g.
  `corepack pnpm install`); use the package manager the project's lockfile names. There is no conda
  or Python env here.
- Tests and typecheck: the project's own scripts in `package.json` first; else `npx vitest run`
  and `npx tsc --noEmit -p <package>`.
- Start servers with Bash `run_in_background`, bound to `0.0.0.0`, so the ports forwarded with
  `PORTS` reach them from the host.
- UI checks: Playwright with headless Chromium. Send a screenshot to the user (Telegram, when the
  session has it) rather than reading the image yourself.
- Don't `pkill -f` a pattern that also matches your own shell's command line.
