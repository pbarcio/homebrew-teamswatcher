# Backlog mockups

Generator for the "TeamsWatcher: Project Spaces mockup" design canvas: the parked
backlog ideas, the commitments ("what I owe") screens, design direction B in dark
and light, and the project management screens. Nothing here is built in the app.

- `python3 gen.py` writes every artboard (`*.dc.html`) and `canvas.json`, pages
  included, into `project/` next to this file (ignored by git).
- `node check_fit.js "$PWD/project"` opens each artboard in Chromium and lists any
  whose content runs past its frame. It needs Playwright (`npm i playwright`).

The made-up names, projects and dates are illustrative only.
