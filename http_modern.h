/***************************************************************

  OpenBCM-Mailbox

  -------------------
  Modern responsive HTTP surface (HTTP-Surface 4 / defhttpsurface 3)
  Default stylesheet, written to http/modern.css if that file
  does not exist yet. The sysop may edit http/modern.css freely,
  it will never be overwritten.
  -------------------

  20261205 DL4STE initial version

 ***************************************************************/

#ifndef HTTP_MODERN_H
#define HTTP_MODERN_H

static const char *modern_css_default[] =
{
"/* OpenBCM - modern web surface (http/modern.css)\n"
" *\n"
" * This file is created once by the mailbox and never overwritten.\n"
" * Change the colours below to adapt the look to your box,\n"
" * delete the file to get the default back.\n"
" *\n"
" * Diese Datei wird einmalig von der Mailbox erzeugt und danach nicht\n"
" * mehr ueberschrieben. Farben unten anpassen; Datei loeschen stellt\n"
" * die Vorgabe wieder her.\n"
" */\n",
":root {\n"
"  --accent: #1f6feb;        /* Akzentfarbe / accent colour */\n"
"  --accent-text: #ffffff;   /* Schrift auf Akzent / text on accent */\n"
"  --bg: #f4f6f9;            /* Seitenhintergrund / page background */\n"
"  --card: #ffffff;          /* Flaechen / cards */\n"
"  --text: #1c2330;\n"
"  --muted: #5b6474;\n"
"  --border: #d9dee7;\n"
"  --pre-bg: #0f1720;        /* Hintergrund Befehlsausgabe */\n"
"  --pre-text: #e6edf3;      /* Schrift Befehlsausgabe */\n"
"  --link: #1f6feb;\n"
"  --radius: 10px;\n"
"  --font: system-ui, -apple-system, \"Segoe UI\", Roboto, Arial, sans-serif;\n"
"  --mono: ui-monospace, SFMono-Regular, Menlo, Consolas, \"Liberation Mono\", monospace;\n"
"  color-scheme: light dark;\n"
"}\n",
"@media (prefers-color-scheme: dark) {\n"
"  :root {\n"
"    --bg: #0d1117; --card: #161b22; --text: #e6edf3; --muted: #9aa4b2;\n"
"    --border: #30363d; --pre-bg: #010409; --pre-text: #e6edf3; --link: #58a6ff;\n"
"  }\n"
"}\n",
"*, *::before, *::after { box-sizing: border-box; }\n"
"html { -webkit-text-size-adjust: 100%; }\n"
"body { margin: 0; background: var(--bg); color: var(--text);\n"
"  font: 16px/1.5 var(--font); }\n"
"a { color: var(--link); }\n"
"a:hover { text-decoration: none; }\n",
"/* Kopfleiste / top bar */\n"
".bar { position: sticky; top: 0; z-index: 10; display: flex;\n"
"  align-items: center; gap: .75rem; padding: .6rem 1rem;\n"
"  background: var(--accent); color: var(--accent-text);\n"
"  box-shadow: 0 1px 4px rgba(0,0,0,.2); }\n"
".bar a { color: inherit; text-decoration: none; }\n"
".brand { display: flex; align-items: center; gap: .6rem; min-width: 0; }\n"
".brand img { height: 32px; width: auto; border-radius: 4px; }\n"
".brand b { font-size: 1.15rem; white-space: nowrap; }\n"
".brand small { opacity: .85; font-size: .8rem; white-space: nowrap;\n"
"  overflow: hidden; text-overflow: ellipsis; }\n"
".who { margin-left: auto; font: 600 .9rem var(--mono);\n"
"  background: rgba(255,255,255,.18); padding: .2rem .55rem;\n"
"  border-radius: 999px; white-space: nowrap; }\n",
".burger { display: none; cursor: pointer; font-size: 1.5rem;\n"
"  line-height: 1; padding: .2rem .4rem; border-radius: 6px; }\n"
".burger:hover { background: rgba(255,255,255,.15); }\n"
".navtgl { position: absolute; opacity: 0; pointer-events: none; }\n",
"/* Aufbau / layout */\n"
".layout { display: flex; max-width: 1280px; margin: 0 auto;\n"
"  gap: 1rem; padding: 1rem; align-items: flex-start; }\n"
".side { flex: 0 0 230px; position: sticky; top: 4.2rem;\n"
"  max-height: calc(100vh - 5rem); overflow-y: auto;\n"
"  background: var(--card); border: 1px solid var(--border);\n"
"  border-radius: var(--radius); padding: .5rem 0; }\n"
".side h3 { margin: .7rem 1rem .2rem; font-size: .72rem;\n"
"  letter-spacing: .08em; text-transform: uppercase; color: var(--muted); }\n"
".side a { display: block; padding: .45rem 1rem; color: var(--text);\n"
"  text-decoration: none; border-left: 3px solid transparent; }\n"
".side a:hover { background: var(--bg); border-left-color: var(--accent); }\n"
"main { flex: 1; min-width: 0; }\n",
"/* Befehlszeile / command line */\n"
".cmd { display: flex; gap: .5rem; margin-bottom: 1rem; }\n"
".cmd input { flex: 1; min-width: 0; font: 1rem var(--mono);\n"
"  padding: .65rem .8rem; border: 1px solid var(--border);\n"
"  border-radius: var(--radius); background: var(--card); color: var(--text); }\n"
".cmd input:focus, .form input:focus, .form textarea:focus {\n"
"  outline: 2px solid var(--accent); outline-offset: 1px; }\n"
"button, .btn { font: 600 1rem var(--font); padding: .65rem 1.1rem;\n"
"  border: 0; border-radius: var(--radius); cursor: pointer;\n"
"  background: var(--accent); color: var(--accent-text);\n"
"  text-decoration: none; display: inline-block; }\n"
"button.sec { background: var(--border); color: var(--text); }\n",
"/* Schnellzugriff / quick tiles */\n"
".tiles { display: grid; gap: .6rem; margin-bottom: 1rem;\n"
"  grid-template-columns: repeat(auto-fill, minmax(150px, 1fr)); }\n"
".tiles a { display: block; padding: .8rem 1rem; background: var(--card);\n"
"  border: 1px solid var(--border); border-radius: var(--radius);\n"
"  color: var(--text); text-decoration: none; font-weight: 600; }\n"
".tiles a small { display: block; font: .8rem var(--mono);\n"
"  color: var(--muted); font-weight: 400; }\n"
".tiles a:hover { border-color: var(--accent); }\n"
".card { background: var(--card); border: 1px solid var(--border);\n"
"  border-radius: var(--radius); padding: 1rem; margin-bottom: 1rem; }\n",
"/* Ausgabe der Mailbox / mailbox output */\n"
"pre, .textfeld { background: var(--pre-bg); color: var(--pre-text);\n"
"  font: 13px/1.45 var(--mono); padding: 1rem; margin: 0 0 1rem;\n"
"  border-radius: var(--radius); overflow-x: auto; white-space: pre; }\n"
"pre a { color: #7cc4ff; }\n"
".wraptgl { position: absolute; opacity: 0; pointer-events: none; }\n"
".wraplbl { display: inline-block; font-size: .85rem; color: var(--muted);\n"
"  cursor: pointer; margin-bottom: .4rem; user-select: none; }\n"
".wraplbl::before { content: \"\\2610  \"; }\n"
".wraptgl:checked + .wraplbl::before { content: \"\\2611  \"; }\n"
".wraptgl:checked ~ pre { white-space: pre-wrap; word-break: break-word; }\n",
"/* Formulare / forms */\n"
".form { display: grid; gap: .8rem; }\n"
".form label { display: grid; gap: .25rem; font-weight: 600; font-size: .9rem; }\n"
".form input, .form textarea { font: 1rem var(--font); width: 100%;\n"
"  padding: .6rem .7rem; border: 1px solid var(--border);\n"
"  border-radius: var(--radius); background: var(--card); color: var(--text); }\n"
".form textarea { font-family: var(--mono); font-size: .9rem;\n"
"  min-height: 16rem; resize: vertical; }\n"
".form .row { display: grid; gap: .8rem; grid-template-columns: 1fr 8rem; }\n"
".form .actions { display: flex; gap: .5rem; flex-wrap: wrap; }\n"
"h1, h2 { font-size: 1.3rem; margin: 0 0 1rem; }\n",
"/* Fusszeile / footer */\n"
".foot { max-width: 1280px; margin: 0 auto; padding: 0 1rem 2rem;\n"
"  color: var(--muted); font-size: .85rem; }\n"
".foot a { color: var(--muted); }\n"
".foot details { margin-top: .5rem; }\n"
".foot summary { cursor: pointer; }\n"
".legal { margin-top: .6rem; font-size: .9rem; }\n"
".legal a { color: var(--muted); }\n",
"/* Smartphone */\n"
"@media (max-width: 800px) {\n"
"  .burger { display: block; }\n"
"  .layout { display: block; padding: .75rem; }\n"
"  .side { display: none; position: static; max-height: none;\n"
"    margin-bottom: .75rem; }\n"
"  .navtgl:checked ~ .layout .side { display: block; }\n"
"  .brand small { display: none; }\n"
"  pre, .textfeld { font-size: 12px; padding: .75rem; }\n"
"  .form .row { grid-template-columns: 1fr 6rem; }\n"
"  .cmd button { padding: .65rem .8rem; }\n"
"}\n",
"/* Login-/Fehlerseite / login and error page */\n"
".msgbox { max-width: 34rem; margin: 3rem auto; padding: 1.5rem;\n"
"  background: var(--card); border: 1px solid var(--border);\n"
"  border-radius: var(--radius); }\n",
NULL
};

#endif
