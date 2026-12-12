/// The stylesheet of the dashboard: one inline `<style>`, no file, no
/// font, no script.
const String dashboardCss = r'''
/*
  Design plan, Telescope for Dox
  - An instrument, not a website: a fixed navy rail on the left (the same
    in both themes, the Dox mark at the top), a calm content area, dense
    tables that read like a log.
  - Colour: neutrals are slate, pulled a little toward the Dox blue
    (#5CC6FF -> #0A5FC2). Blue is the accent only (links, focus, the
    active item). Status has its own colours: ok green, warning amber,
    error red, never the accent.
  - Type: the system UI face for text, the system mono face for anything
    a developer copies (paths, SQL, ids, values). Numbers use tabular
    figures so durations line up.
  - Form over words: a coloured stripe on rows that failed or were slow,
    pills for methods and statuses, chips for tags.
  - Light and dark are two palettes, both tuned by hand.
*/
:root{
  --font:system-ui,-apple-system,"Segoe UI",Roboto,"Helvetica Neue",Arial,sans-serif;
  --mono:ui-monospace,"SF Mono",SFMono-Regular,Menlo,Consolas,"Liberation Mono",monospace;
  --t-xs:11.5px;--t-sm:12.5px;--t-md:13.5px;--t-lg:15px;--t-xl:19px;--t-2xl:23px;
  --s1:4px;--s2:8px;--s3:12px;--s4:16px;--s5:24px;--s6:32px;
  --r-sm:4px;--r:7px;--r-lg:11px;
  --rail:236px;

  --bg:#f3f6f9;--panel:#ffffff;--sunk:#eef2f7;--line:#d9e1eb;--line-soft:#e7ecf2;
  --ink:#132033;--ink-2:#3b4a5f;--muted:#68778c;
  --accent:#0a63c4;--accent-soft:#e2eefb;--accent-ink:#ffffff;--mail-bg:#ffffff;
  --c-query:#257de0;--c-http:#f47230;--c-redis:#00b894;--tl-root:#c7d2df;--tl-app:#dde4ec;
  --rail-bg:#e8edf3;--rail-ink:#22324a;--rail-strong:#0d1b2e;--rail-muted:#56667c;--rail-hover:#dce4ed;--rail-on:#d3e3f6;--rail-accent:#0a63c4;--rail-scroll:#b6c3d3;
  --ok:#147a44;--ok-bg:#e1f3e8;--warn:#965800;--warn-bg:#fcefd6;--err:#b42318;--err-bg:#fde6e3;--info:#0a63c4;--info-bg:#e2eefb;
  --j-key:#0a5cb3;--j-str:#1d7a52;--j-num:#a1560b;--j-lit:#9b3a76;--j-punct:#7a889b;
  --sql-kw:#0a5cb3;--sql-str:#1d7a52;--sql-num:#a1560b;--sql-param:#9b3a76;
  --shadow:0 1px 2px rgba(16,32,51,.06),0 1px 1px rgba(16,32,51,.04);
}
:root{color-scheme:light dark}
:root[data-theme="light"]{color-scheme:light}
@media (prefers-color-scheme:dark){:root:not([data-theme="light"]){
  --bg:#0c141f;--panel:#111b28;--sunk:#0e1723;--line:#213146;--line-soft:#1a2738;
  --ink:#e3ebf5;--ink-2:#b5c3d5;--muted:#7f92a9;
  --accent:#5cb8ff;--accent-soft:rgba(92,184,255,.13);--accent-ink:#06121f;
  --rail-bg:#080f18;--rail-ink:#c2cfdf;--rail-muted:#6f84a0;--rail-hover:#0f1c2c;--rail-on:#13283f;--rail-accent:#5cc6ff;--rail-strong:#ffffff;--rail-scroll:#1d3550;
  --c-query:#338ced;--c-http:#e76624;--c-redis:#00a888;--tl-root:#3b4e66;--tl-app:#4a5e78;
  --ok:#52c68e;--ok-bg:rgba(82,198,142,.13);--warn:#e7ad45;--warn-bg:rgba(231,173,69,.13);--err:#ff7f74;--err-bg:rgba(255,127,116,.13);--info:#5cb8ff;--info-bg:rgba(92,184,255,.13);
  --j-key:#7cc4ff;--j-str:#7fd4a8;--j-num:#f0b45e;--j-lit:#e391c2;--j-punct:#6d8098;
  --sql-kw:#7cc4ff;--sql-str:#7fd4a8;--sql-num:#f0b45e;--sql-param:#e391c2;
  --shadow:0 1px 2px rgba(0,0,0,.35);
}}
:root[data-theme="dark"]{color-scheme:dark;
  --bg:#0c141f;--panel:#111b28;--sunk:#0e1723;--line:#213146;--line-soft:#1a2738;
  --ink:#e3ebf5;--ink-2:#b5c3d5;--muted:#7f92a9;
  --accent:#5cb8ff;--accent-soft:rgba(92,184,255,.13);--accent-ink:#06121f;
  --rail-bg:#080f18;--rail-ink:#c2cfdf;--rail-muted:#6f84a0;--rail-hover:#0f1c2c;--rail-on:#13283f;--rail-accent:#5cc6ff;--rail-strong:#ffffff;--rail-scroll:#1d3550;
  --c-query:#338ced;--c-http:#e76624;--c-redis:#00a888;--tl-root:#3b4e66;--tl-app:#4a5e78;
  --ok:#52c68e;--ok-bg:rgba(82,198,142,.13);--warn:#e7ad45;--warn-bg:rgba(231,173,69,.13);--err:#ff7f74;--err-bg:rgba(255,127,116,.13);--info:#5cb8ff;--info-bg:rgba(92,184,255,.13);
  --j-key:#7cc4ff;--j-str:#7fd4a8;--j-num:#f0b45e;--j-lit:#e391c2;--j-punct:#6d8098;
  --sql-kw:#7cc4ff;--sql-str:#7fd4a8;--sql-num:#f0b45e;--sql-param:#e391c2;
  --shadow:0 1px 2px rgba(0,0,0,.35);
}
*{box-sizing:border-box}
html{-webkit-text-size-adjust:100%}
body{margin:0;background:var(--bg);color:var(--ink);font:var(--t-md)/1.5 var(--font);overflow-x:hidden}
a{color:var(--accent);text-decoration:none}
a:hover{text-decoration:underline}
:focus-visible{outline:2px solid var(--accent);outline-offset:2px;border-radius:var(--r-sm)}
code,pre,.mono{font-family:var(--mono);font-size:var(--t-sm)}
.num{font-variant-numeric:tabular-nums}
h1,h2,h3{text-wrap:balance;margin:0;font-weight:640;letter-spacing:-.01em}
@media (prefers-reduced-motion:reduce){*{transition:none!important}}

/* shell */
.shell{display:grid;grid-template-columns:var(--rail) minmax(0,1fr);min-height:100vh}
.rail{position:sticky;top:0;height:100vh;display:flex;flex-direction:column;overflow:hidden;background:var(--rail-bg);border-right:1px solid var(--line);color:var(--rail-ink)}
.rail .brand{flex:none;box-sizing:border-box;height:57px;padding:0 20px;border-bottom:1px solid var(--rail-hover)}
.navs{flex:1;min-height:0;overflow-y:auto;overscroll-behavior:contain;padding:0 var(--s3) var(--s5);scrollbar-width:thin;scrollbar-color:var(--rail-scroll) transparent}
.railfoot{flex:none;padding:var(--s3) var(--s3) var(--s4);border-top:1px solid var(--rail-hover)}
.theme{display:flex;gap:2px;padding:2px;border-radius:var(--r);background:var(--rail-hover)}
.theme a{flex:1;display:inline-flex;align-items:center;justify-content:center;gap:5px;height:26px;border-radius:5px;color:var(--rail-muted);font-size:var(--t-xs);font-weight:550}
.theme a:hover{color:var(--rail-ink);text-decoration:none}
.theme a[aria-current]{background:var(--rail-on);color:var(--rail-strong);box-shadow:inset 0 0 0 1px color-mix(in srgb,var(--rail-accent) 35%,transparent)}
.theme a[aria-current] svg{color:var(--rail-accent)}
.theme svg{width:13px;height:13px}
.rail :focus-visible{outline-color:var(--rail-accent)}
.navs::-webkit-scrollbar{width:8px}.navs::-webkit-scrollbar-thumb{background:var(--rail-scroll);border-radius:8px}
.brand{display:flex;align-items:center;gap:10px;padding:var(--s1) var(--s2) var(--s4);color:var(--rail-strong);font-weight:650;font-size:var(--t-lg);letter-spacing:-.01em}
.brand svg{width:26px;height:26px;flex:none}
.brand small{display:block;font-size:var(--t-xs);font-weight:500;color:var(--rail-muted);letter-spacing:.02em}
.navgroup{margin-top:var(--s3)}
.navgroup h4{margin:0 0 var(--s1);padding:0 var(--s2);font-size:10.5px;font-weight:600;letter-spacing:.09em;text-transform:uppercase;color:var(--rail-muted)}
.nav{display:flex;align-items:center;gap:10px;padding:6px var(--s2);border-radius:var(--r);color:var(--rail-ink);font-size:var(--t-md)}
.nav:hover{background:var(--rail-hover);text-decoration:none}
.nav svg{width:16px;height:16px;flex:none;opacity:.7}
.nav .n{margin-left:auto;font-size:var(--t-xs);color:var(--rail-muted);font-variant-numeric:tabular-nums}
.nav.on{background:var(--rail-on);color:var(--rail-strong);font-weight:550;box-shadow:inset 2px 0 0 var(--rail-accent)}
.nav.on svg{opacity:1;color:var(--rail-accent)}
.nav.on .n{color:var(--rail-ink)}
.nav.zero{color:var(--rail-muted)}
.nav.zero svg{opacity:.45}

.main{min-width:0;display:flex;flex-direction:column}
.top{position:sticky;top:0;z-index:5;display:flex;flex-wrap:wrap;align-items:center;gap:var(--s3);padding:var(--s3) var(--s5);background:color-mix(in srgb,var(--bg) 88%,transparent);backdrop-filter:blur(8px);border-bottom:1px solid var(--line)}
.top h1{font-size:var(--t-xl);margin-right:auto;display:flex;align-items:baseline;gap:var(--s2);min-width:0}
.top h1 .sub{font-size:var(--t-sm);font-weight:500;color:var(--muted)}
.top h1 .back{display:inline-flex;align-items:center;gap:4px;margin-right:var(--s2);padding:3px 9px 3px 6px;border:1px solid var(--line);border-radius:var(--r);background:var(--panel);font-size:var(--t-sm);font-weight:500;color:var(--ink-2);align-self:center}
.top h1 .back:hover{border-color:var(--accent);color:var(--accent);text-decoration:none}
.top h1 .back svg{width:14px;height:14px}
.crumb{font-size:var(--t-sm);font-weight:500;color:var(--muted)}
.crumb a{color:var(--muted)}
.tools{display:flex;flex-wrap:wrap;align-items:center;gap:var(--s2)}
.search{display:flex;align-items:center;gap:6px;height:32px;padding:0 var(--s2);border:1px solid var(--line);border-radius:var(--r);background:var(--panel);color:var(--muted)}
.search:focus-within{border-color:var(--accent);box-shadow:0 0 0 3px var(--accent-soft)}
.search svg{width:14px;height:14px}
.search input{border:0;outline:0;background:transparent;color:var(--ink);font:var(--t-sm) var(--mono);width:300px;padding:0}
.search .x{color:var(--muted);font-size:16px;line-height:1;padding:0 2px}
.search .x:hover{color:var(--err);text-decoration:none}
.help .pop{width:340px;font-size:var(--t-sm)}
.help .pop ul{margin:0 0 var(--s2);padding-left:18px;color:var(--ink-2)}
.help .pop li{margin:2px 0}
.help .pop a{margin-right:6px;white-space:nowrap}
.help summary{width:32px;justify-content:center;padding:0}
a.find:hover{text-decoration:none;filter:brightness(1.1)}
.found{display:flex;flex-wrap:wrap;align-items:center;gap:var(--s2) var(--s3);color:var(--ink-2);font-size:var(--t-sm)}
.found q{font-family:var(--mono);color:var(--ink);overflow-wrap:anywhere}
.found .chip a{color:var(--muted);font-size:15px;line-height:1}
.found .chip a:hover{color:var(--err);text-decoration:none}
.found .clear{margin-left:auto}
.search input::placeholder{font-family:var(--font);color:var(--muted)}
.btn{display:inline-flex;align-items:center;gap:6px;height:32px;padding:0 var(--s3);border:1px solid var(--line);border-radius:var(--r);background:var(--panel);color:var(--ink);font:500 var(--t-sm) var(--font);cursor:pointer;white-space:nowrap;text-decoration:none}
.btn:hover{border-color:color-mix(in srgb,var(--accent) 45%,var(--line));text-decoration:none}
.btn svg{width:14px;height:14px}
.btn.on{background:var(--accent-soft);border-color:color-mix(in srgb,var(--accent) 40%,var(--line));color:var(--accent)}
.btn.primary{background:var(--accent);border-color:var(--accent);color:var(--accent-ink)}
.btn.danger{color:var(--err)}
.btn.danger.solid{background:var(--err);border-color:var(--err);color:var(--accent-ink)}
.dot{width:7px;height:7px;border-radius:50%;background:currentColor;display:inline-block}
.live .dot{background:var(--ok)}
details.confirm{position:relative}
details.confirm summary{list-style:none}
details.confirm summary::-webkit-details-marker{display:none}
details.confirm[open] .pop{display:block}
.pop{display:none;position:absolute;right:0;top:38px;width:260px;padding:var(--s3);background:var(--panel);border:1px solid var(--line);border-radius:var(--r);box-shadow:0 8px 24px rgba(16,32,51,.18);z-index:10}
.pop p{margin:0 0 var(--s3);color:var(--ink-2)}
.paused{display:flex;align-items:center;gap:var(--s3);margin:var(--s4) var(--s5) 0;padding:var(--s2) var(--s3);border:1px solid color-mix(in srgb,var(--warn) 35%,transparent);background:var(--warn-bg);color:var(--warn);border-radius:var(--r);font-weight:550}
.paused svg{width:16px;height:16px;flex:none}
.paused span{flex:1;color:var(--ink-2);font-weight:400}
.content{padding:var(--s4) var(--s5) var(--s6);display:flex;flex-direction:column;gap:var(--s4);min-width:0}

/* table */
.card{background:var(--panel);border:1px solid var(--line);border-radius:var(--r-lg);box-shadow:var(--shadow);min-width:0}
.scroll{overflow-x:auto;border-radius:var(--r-lg)}
table.t{width:100%;border-collapse:separate;border-spacing:0;font-size:var(--t-md)}
.t th{position:sticky;top:0;z-index:1;text-align:left;font-size:var(--t-xs);font-weight:600;letter-spacing:.05em;text-transform:uppercase;color:var(--muted);background:var(--sunk);padding:8px var(--s3);border-bottom:1px solid var(--line);white-space:nowrap}
.t td{padding:7px var(--s3);border-bottom:1px solid var(--line-soft);vertical-align:middle}
.t tr:last-child td{border-bottom:0}
.t tbody tr{position:relative}
.t tbody tr:hover td{background:color-mix(in srgb,var(--accent-soft) 55%,transparent)}
.t td:first-child{box-shadow:inset 3px 0 0 transparent}
.t tr.err td:first-child{box-shadow:inset 3px 0 0 var(--err)}
.t tr.warn td:first-child{box-shadow:inset 3px 0 0 var(--warn)}
.t .r{text-align:right}
.t .fit{width:1%;white-space:nowrap}
.t td.when{color:var(--muted);white-space:nowrap;font-size:var(--t-sm)}
.go{color:inherit}
.go::after{content:"";position:absolute;inset:0}
.go:hover{text-decoration:none}
.go:focus-visible::after{outline:2px solid var(--accent);outline-offset:-2px;border-radius:var(--r-sm)}
.cut{display:block;max-width:56ch;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.cut.wide{max-width:88ch}
.path{font-family:var(--mono);font-size:var(--t-sm);color:var(--ink)}
.dim{color:var(--muted)}
.empty{padding:var(--s6) var(--s5);text-align:center;color:var(--muted)}
.empty strong{display:block;color:var(--ink);font-size:var(--t-lg);margin-bottom:var(--s1)}
.pager{display:flex;align-items:center;justify-content:space-between;gap:var(--s3);color:var(--muted);font-size:var(--t-sm)}
.pager .btn[aria-disabled="true"]{opacity:.45;pointer-events:none}

/* pills, chips */
.pill{display:inline-flex;align-items:center;height:20px;padding:0 7px;border-radius:999px;font:600 var(--t-xs)/1 var(--font);letter-spacing:.02em;white-space:nowrap;background:var(--sunk);color:var(--ink-2);font-variant-numeric:tabular-nums}
.pill.m{font-family:var(--mono);border-radius:var(--r-sm);min-width:52px;justify-content:center}
.pill.ok{background:var(--ok-bg);color:var(--ok)}
.pill.warn{background:var(--warn-bg);color:var(--warn)}
.pill.err{background:var(--err-bg);color:var(--err)}
.pill.info{background:var(--info-bg);color:var(--info)}
.chips{display:flex;flex-wrap:wrap;gap:6px}
.chip{display:inline-flex;align-items:center;gap:6px;height:24px;padding:0 9px;border:1px solid var(--line);border-radius:999px;background:var(--panel);color:var(--ink-2);font:var(--t-sm) var(--mono);max-width:100%;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
a.chip:hover{border-color:var(--accent);color:var(--accent);text-decoration:none}
.chip form{display:inline;margin:0}
.chip button{border:0;background:none;color:var(--muted);cursor:pointer;padding:0 0 0 2px;font-size:15px;line-height:1}
.chip button:hover{color:var(--err)}

/* detail */
.head{padding:var(--s4) var(--s5)}
.head .lead{display:flex;flex-wrap:wrap;align-items:center;gap:var(--s2);font-size:var(--t-lg);font-weight:600;word-break:break-all}
.head .lead>*{min-width:0}
.head .lead .path{font-size:var(--t-lg);font-weight:550;overflow-wrap:anywhere;word-break:normal}
.head>.code{margin-top:var(--s3)}
.head>.code:first-child{margin-top:0}
.head .msg .where{display:block;margin-top:var(--s1);font:var(--t-sm) var(--mono);color:var(--muted)}
.head .msg{margin-top:var(--s2);font-size:var(--t-lg);color:var(--ink);overflow-wrap:anywhere;white-space:pre-wrap}
.facts{display:grid;grid-template-columns:repeat(auto-fill,minmax(170px,1fr));gap:var(--s3) var(--s5);margin:var(--s4) 0 0;padding-top:var(--s4);border-top:1px solid var(--line-soft)}
.facts div{min-width:0}
.facts .all{grid-column:1/-1}
.facts dt{font-size:var(--t-xs);font-weight:600;letter-spacing:.05em;text-transform:uppercase;color:var(--muted);margin-bottom:2px}
.facts dd{margin:0;overflow-wrap:anywhere;font-variant-numeric:tabular-nums}
.sect{padding:var(--s4) var(--s5)}
.sect h2{font-size:var(--t-lg);margin-bottom:var(--s3);display:flex;align-items:center;gap:var(--s2)}
.sect h2 .n{font-size:var(--t-xs);font-weight:600;color:var(--muted);background:var(--sunk);border-radius:999px;padding:1px 7px}

/* tabs without script: a radio per tab */
.tabs>input{position:absolute;opacity:0;pointer-events:none}
.tabbar{display:flex;flex-wrap:wrap;gap:2px;padding:0 var(--s4);border-bottom:1px solid var(--line)}
.tabbar label{display:inline-flex;align-items:center;gap:6px;padding:10px var(--s3) 9px;margin-bottom:-1px;border-bottom:2px solid transparent;color:var(--muted);font-weight:550;cursor:pointer;white-space:nowrap}
.tabbar label:hover{color:var(--ink)}
.tabbar .n{font-size:var(--t-xs);color:var(--muted);background:var(--sunk);border-radius:999px;padding:0 6px;font-variant-numeric:tabular-nums}
.panel{display:none;padding:var(--s4)}
.panel.flush{padding:0}
.panel-pad{padding:var(--s4)}
.crumb::before{content:"/";margin-right:var(--s2);color:var(--line)}
TABRULES

/* code views */
.code{margin:0;padding:var(--s3) var(--s4);background:var(--sunk);border:1px solid var(--line-soft);border-radius:var(--r);overflow:auto;max-height:560px;font:var(--t-sm)/1.6 var(--mono);white-space:pre-wrap;overflow-wrap:anywhere;tab-size:2}
.j-k{color:var(--j-key)}.j-s{color:var(--j-str)}.j-n{color:var(--j-num)}.j-l{color:var(--j-lit);font-style:italic}.j-p{color:var(--j-punct)}
.j-h{color:var(--muted);background:repeating-linear-gradient(-45deg,transparent 0 4px,var(--line-soft) 4px 6px);border-radius:3px;padding:0 3px}
.j-cut{color:var(--muted);font-style:italic}
.sql .kw{color:var(--sql-kw);font-weight:600}.sql .s{color:var(--sql-str)}.sql .nm{color:var(--sql-num)}.sql .pa{color:var(--sql-param)}
.kv{display:grid;grid-template-columns:minmax(120px,max-content) minmax(0,1fr);gap:0;font-size:var(--t-sm)}
.kv>div{display:contents}
.kv dt,.kv dd{padding:6px var(--s3);border-bottom:1px solid var(--line-soft);margin:0}
.kv dt{font-family:var(--mono);color:var(--muted);white-space:nowrap}
.kv dd{font-family:var(--mono);overflow-wrap:anywhere}
.frames{list-style:none;margin:0;padding:0;max-height:520px;overflow:auto;border:1px solid var(--line-soft);border-radius:var(--r);font:var(--t-sm)/1.5 var(--mono)}
.frames li{display:grid;grid-template-columns:3.2em minmax(0,1fr);gap:var(--s2);padding:5px var(--s3);border-bottom:1px solid var(--line-soft)}
.frames li:last-child{border-bottom:0}
.frames .i{color:var(--muted);text-align:right}
.frames .f{color:var(--ink);font-weight:600}
.frames .at{color:var(--muted);overflow-wrap:anywhere}
.frames li.app{background:color-mix(in srgb,var(--accent-soft) 70%,transparent);box-shadow:inset 3px 0 0 var(--accent)}
.frames li.app .at{color:var(--ink-2)}
.frames li.lib .f{color:var(--muted);font-weight:400}
.frames li.lib .at{opacity:.8}
.frames li.gap{display:block;height:3px;padding:0;background:var(--sunk)}
iframe.mail{width:100%;height:560px;border:0;background:var(--mail-bg);border-radius:0 0 var(--r-lg) var(--r-lg)}
.note{color:var(--muted);font-size:var(--t-sm)}
.form{display:flex;flex-wrap:wrap;gap:var(--s2);align-items:center}
.form input[type=text]{height:32px;min-width:240px;flex:1;max-width:420px;padding:0 var(--s3);border:1px solid var(--line);border-radius:var(--r);background:var(--panel);color:var(--ink);font:var(--t-sm) var(--mono)}
.form input[type=text]:focus{outline:0;border-color:var(--accent);box-shadow:0 0 0 3px var(--accent-soft)}

/* trace explorer: a waterfall and a span panel, no script. A row is a
   label of a hidden radio; radio, row and pane sit side by side, so
   the checked radio shows its pane with one sibling rule for all rows
   (no history entry). A #s-<id> deep link does the same while no radio
   is checked. The pane is a drawer at the right (at the bottom on a
   small screen). Bars: categorical slots 1-3 of
   the validated reference palette (query blue, HTTP orange, Redis
   aqua), stepped for each theme; the root is neutral; slow is the
   warning status, errors the error status; events are diamonds. Every
   mark has a label and an icon, so colour is never alone. */
.trace{--labw:340px;--pad:72px;--top:57px;padding:0;scroll-margin-top:72px}
.tr-head{display:grid;gap:var(--s3);padding:var(--s4) var(--s5);border-bottom:1px solid var(--line-soft)}
.tr-title{display:flex;flex-wrap:wrap;align-items:center;gap:var(--s2);min-width:0}
.tr-title h2{font-size:var(--t-lg);margin-right:var(--s1)}
.tr-name{font:600 var(--t-md) var(--mono);overflow-wrap:anywhere}
.tr-stats{display:flex;flex-wrap:wrap;gap:var(--s2) var(--s6);margin:0}
.tr-stats dt,.pn-time dt{font-size:var(--t-xs);font-weight:600;letter-spacing:.05em;text-transform:uppercase;color:var(--muted)}
.tr-stats dd{margin:2px 0 0;font-size:var(--t-lg);font-weight:650;font-variant-numeric:tabular-nums}
.tr-stats dd.bad{color:var(--err)}
.tr-break{display:grid;gap:var(--s2)}
.tr-stack{display:flex;gap:2px;height:8px;border-radius:4px;overflow:hidden;background:var(--sunk)}
.tr-stack span{display:block;min-width:2px}
.tr-legend{list-style:none;display:flex;flex-wrap:wrap;gap:4px var(--s5);margin:0;padding:0;font-size:var(--t-xs);color:var(--ink-2)}
.tr-legend li{display:flex;align-items:center;gap:6px}
.tr-legend b{font-weight:600;font-variant-numeric:tabular-nums;color:var(--ink)}
.sw{display:inline-block;width:10px;height:10px;border-radius:3px;flex:none}
.c-root{background:var(--tl-root)}.c-root.bad{background:var(--err)}
.c-query{background:var(--c-query)}.c-http{background:var(--c-http)}.c-redis{background:var(--c-redis)}
.c-app{background:repeating-linear-gradient(135deg,var(--tl-app) 0 2px,transparent 2px 5px),var(--sunk)}
.c-slow{background:var(--warn)}
.tr-flags{list-style:none;display:grid;gap:6px;margin:0;padding:var(--s3) var(--s5);font-size:var(--t-sm);color:var(--ink-2);background:var(--sunk);border-bottom:1px solid var(--line-soft)}
.tr-flags li{display:flex;align-items:baseline;gap:var(--s2);min-width:0}
.tr-filters{display:flex;flex-wrap:wrap;gap:6px;padding:var(--s3) var(--s5)}
.tr-filters .chip{font-family:var(--font)}
.tr-filters .chip b{font-weight:600;color:var(--muted)}
.tr-filters .chip.on{background:var(--accent-soft);border-color:var(--accent);color:var(--accent)}
.tr-filters .chip.on b{color:var(--accent)}
.tr-main{border-top:1px solid var(--line-soft)}
.trace:is(:has(.sel:checked:not(#sel-none)),:not(:has(.sel:checked)):has(.tgt:target)) .tr-wf{--labw:250px}
.tr-wf{min-width:0}
.tr-axis{grid-column:1;position:sticky;top:var(--top);z-index:3;display:grid;grid-template-columns:var(--labw) minmax(0,1fr);background:var(--sunk);border-bottom:1px solid var(--line)}
.tr-axis .tr-lab{font-size:var(--t-xs);font-weight:600;letter-spacing:.05em;text-transform:uppercase;color:var(--muted)}
.tr-ticks{position:relative;height:30px;margin:0 var(--pad) 0 var(--s3)}
.tr-ticks span{position:absolute;top:8px;transform:translateX(-50%);font-size:11px;color:var(--muted);white-space:nowrap;font-variant-numeric:tabular-nums}
.tr-ticks span.first{transform:none}
.tr-ticks span.last{transform:translateX(-100%);color:var(--ink-2);font-weight:600}
.tr-rows{display:grid;grid-template-columns:minmax(0,1fr);grid-template-rows:repeat(var(--rows),auto) minmax(0,1fr);grid-auto-columns:auto;align-items:start}
.tr-rows>*,.tr-group>*,.kids>*{grid-column:1}
.tr-rows:has(.sel:checked:not(#sel-none)){min-height:min(560px,calc(100vh - var(--top) - 40px))}
/* the grid lines: placed on the area of the rows, out of the flow (an
   absolute grid child takes no cell) */
.tr-rows{position:relative}
.tr-grid{grid-column:1/2;grid-row:2/-1;position:absolute;inset:0;pointer-events:none}
.tr-gl{position:absolute;top:0;bottom:0;left:calc(var(--labw) + var(--s3));right:var(--pad)}
.tr-gl i{position:absolute;top:0;bottom:0;border-left:1px dashed var(--line-soft)}
.tr-row{position:relative;display:grid;grid-template-columns:var(--labw) minmax(0,1fr);align-items:center;min-height:27px;color:inherit;border-bottom:1px solid var(--line-soft)}
.tr-row:hover{text-decoration:none;background:color-mix(in srgb,var(--accent-soft) 55%,transparent)}
.tr-row:focus-visible{outline:2px solid var(--accent);outline-offset:-2px;border-radius:0}
.tr-row.err{box-shadow:inset 3px 0 0 var(--err)}
.tr-lab{position:relative;display:flex;align-items:center;gap:6px;min-width:0;padding:3px var(--s3);font-size:var(--t-sm);white-space:nowrap;overflow:hidden}
.tr-lab svg{width:14px;height:14px;flex:none;color:var(--muted)}
.tr-lab .op{flex:0 1 auto;min-width:0;overflow:hidden;text-overflow:ellipsis;font:var(--t-sm) var(--mono);color:var(--ink)}
.tr-lab .desc{flex:1 1 0;min-width:0;overflow:hidden;text-overflow:ellipsis;font-size:var(--t-xs);color:var(--muted)}
.tr-lab .cnt{flex:none;font:600 var(--t-xs) var(--mono);color:var(--warn)}
.flag{flex:none;padding:2px 5px;border-radius:4px;font:700 10px/1.2 var(--font);letter-spacing:.02em}
.flag.err{background:var(--err-bg);color:var(--err)}
.flag.slow,.flag.nplus{background:var(--warn-bg);color:var(--warn)}
.d0 .tr-lab{font-weight:600}
.d0 .tr-lab .op{font-weight:600}
.d1 .tr-lab{padding-left:30px}
.d2 .tr-lab{padding-left:50px}
.d1 .tr-guide,.d2 .tr-guide{position:absolute;top:0;bottom:0;left:18px;width:8px;border-left:1px solid var(--line)}
.d1 .tr-guide::after,.d2 .tr-guide::after{content:"";position:absolute;left:0;top:50%;width:8px;border-top:1px solid var(--line)}
.d2 .tr-guide{left:38px}
.d2 .tr-guide::before{content:"";position:absolute;top:0;bottom:0;left:-20px;border-left:1px solid var(--line)}
.tr-group{display:contents}
.gt{position:absolute;opacity:0;width:1px;height:1px;pointer-events:none}
.grp .tr-lab{cursor:pointer}
.grp .tr-track{display:block;color:inherit}
.grp .tr-track:hover{text-decoration:none}
.gt:focus-visible~.grp{outline:2px solid var(--accent);outline-offset:-2px}
.kids{display:none}
/* a rule with :has() stands alone: a browser without it drops only that rule */
.gt:checked~.kids{display:contents}
.kids:has(.sel:checked){display:contents}
.trace:not(:has(.sel:checked)) .kids:has(.tgt:target){display:contents}
.caret{position:absolute;left:14px;top:50%;width:0;height:0;margin-top:-4px;border:4px solid transparent;border-left:5px solid var(--muted);transition:transform .12s;transform-origin:2px 4px}
.grp .tr-guide::after{display:none}
.grp .tr-guide{bottom:50%}
.gt:checked~.grp .caret{transform:rotate(90deg)}
.tr-group:has(.kids .sel:checked) .caret{transform:rotate(90deg)}
.trace:not(:has(.sel:checked)) .tr-group:has(.kids .tgt:target) .caret{transform:rotate(90deg)}
.tr-track{position:relative;height:27px;margin:0 var(--pad) 0 var(--s3)}
.tr-bar{position:absolute;top:9px;height:9px;border-radius:2px;min-width:2px}
.d0 .tr-bar{top:5px;height:17px;border-radius:3px}
.tr-gap{position:absolute;top:5px;height:17px;background:repeating-linear-gradient(135deg,transparent 0 3px,color-mix(in srgb,var(--panel) 50%,transparent) 3px 6px)}
.tr-span{position:absolute;top:13px;height:1px;background:var(--c-query);opacity:.45}
.tr-dur{position:absolute;top:5px;padding-left:6px;font-size:11px;line-height:17px;color:var(--ink-2);white-space:nowrap;font-variant-numeric:tabular-nums}
.tr-dur.before{padding:0 6px 0 0}
.tr-dur.in{padding-right:6px;color:var(--ink);font-weight:600}
.tr-dur.mk{color:var(--muted)}
.tr-dia{position:absolute;top:9px;width:8px;height:8px;margin-left:-4px;transform:rotate(45deg);border-radius:1px;background:var(--muted);box-shadow:0 0 0 2px var(--panel)}
.tr-dia.bad{background:var(--err)}
.tr-dia.old{background:var(--panel);box-shadow:inset 0 0 0 1.5px var(--muted)}
.tr-legend .tr-dia{position:static;margin:0 3px;box-shadow:none}
.tr-none{grid-column:1}
.tr-none,.tr-cut,.tr-big{margin:0;padding:var(--s3) var(--s5)}
.tgt{position:fixed;top:0;left:0;width:0;height:0;overflow:hidden}
.sel{position:fixed;top:0;left:0;width:1px;height:1px;margin:0;opacity:0}
label.tr-row,.grp label.tr-track,label.lnk,.pn-close{cursor:pointer}
label.lnk{color:var(--accent)}
label.lnk:hover{text-decoration:underline}
.pn-links{display:flex;flex-wrap:wrap;align-items:center;gap:var(--s3)}
.pn-deep{font-size:var(--t-sm)}
/* a selected pane fills the second column next to all rows (its size
   does not count, so the rows keep theirs); its inside sticks below the
   axis and scrolls */
.tr-rows>.pane,.tr-group>.pane,.kids>.pane{grid-column:2;grid-row:2/-1}
.pane{display:none;align-self:stretch;width:min(400px,38vw);min-height:0;contain:size;overflow:clip;border-left:1px solid var(--line);background:var(--panel)}
/* the inside sticks below the axis and never leaves the cell: at most
   the height of the cell and of the screen; the head stays, the body
   scrolls */
.pn-in{position:sticky;top:calc(var(--top) + 31px);display:flex;flex-direction:column;max-height:min(100%,calc(100vh - var(--top) - 31px))}
.pn-in>.pn-head{flex:none;margin:0;padding:var(--s4) var(--s4) var(--s3)}
.pn-body{flex:1 1 auto;min-height:0;overflow-x:hidden;overflow-y:auto;overscroll-behavior:contain;padding:var(--s3) var(--s4) var(--s4);scrollbar-width:thin;scrollbar-color:var(--line) transparent}
.pn-body::-webkit-scrollbar{width:8px}.pn-body::-webkit-scrollbar-thumb{background:var(--line);border-radius:8px}
.pn-body pre,.pn-body .frames,.pn-body .kv{max-width:100%}
/* in the narrow pane a key stands above its value */
.pn-body .kv{grid-template-columns:minmax(0,1fr)}
.pn-body .kv dt{white-space:normal;overflow-wrap:break-word;padding-bottom:0;border-bottom:0}
.pn-body .kv dd{padding-top:2px}
/* the same rules for every row: radio, row and pane side by side */
.sel:checked+.tr-row+.pane{display:block}
.trace:not(:has(.sel:checked)) .tgt:target+.sel+.tr-row+.pane{display:block}
.sel:checked+.tr-row{background:var(--accent-soft);box-shadow:inset 3px 0 0 var(--accent)}
.trace:not(:has(.sel:checked)) .tgt:target+.sel+.tr-row{background:var(--accent-soft);box-shadow:inset 3px 0 0 var(--accent)}
.sel:focus-visible+.tr-row{outline:2px solid var(--accent);outline-offset:-2px}
.pn-head{display:grid;gap:var(--s2);padding-bottom:var(--s3);margin-bottom:var(--s3);border-bottom:1px solid var(--line-soft)}
.pn-title{display:flex;align-items:flex-start;gap:var(--s2)}
.pn-title svg{width:16px;height:16px;flex:none;margin-top:2px;color:var(--muted)}
.pn-title .op{flex:1;min-width:0;font:600 var(--t-md) var(--mono);overflow-wrap:anywhere}
.pn-close{flex:none;padding:0 6px;border-radius:var(--r-sm);font-size:20px;line-height:1;color:var(--muted)}
.pn-close:hover{color:var(--err);text-decoration:none;background:var(--sunk)}
.pn-desc{margin:0;font-size:var(--t-sm);color:var(--ink-2);overflow-wrap:anywhere}
.pn-time{display:flex;flex-wrap:wrap;gap:var(--s2) var(--s5);margin:0}
.pn-time dd{margin:2px 0 0;font-weight:600;font-variant-numeric:tabular-nums}
.pn-share{display:inline-block;width:56px;height:6px;margin-right:6px;border-radius:3px;overflow:hidden;vertical-align:middle;background:var(--sunk)}
.pn-share i{display:block;height:100%;background:var(--accent)}
.pn-open{justify-self:start;height:28px}
.pn-body h3{margin:var(--s4) 0 var(--s2);font-size:var(--t-sm);color:var(--ink-2)}
.pn-body .facts{margin:0;padding:0;border:0;grid-template-columns:repeat(auto-fill,minmax(140px,1fr));gap:var(--s2) var(--s4)}
.pn-body .code{max-height:300px}
.pn-body .frames{max-height:240px}
.pn-pills{display:flex;gap:6px;margin-top:var(--s2)}
.pn-pills:empty{display:none}
.pn-n1{margin:0 0 var(--s3);font-size:var(--t-sm);color:var(--ink-2)}
.pn-runs{margin:0;padding-left:22px;font-size:var(--t-sm)}
.pn-runs li{padding:2px 0}
.pn-runs .num{float:right;color:var(--muted)}
@media (max-width:860px){
  .shell{grid-template-columns:minmax(0,1fr);grid-template-rows:auto 1fr}
  .rail{position:static;height:auto;padding:var(--s2) var(--s3);flex-direction:row;align-items:center;gap:var(--s3);overflow:visible;white-space:nowrap;border-right:0}
  .rail .brand{height:auto;padding:0;border:0}
  .navs{display:flex;gap:var(--s3);overflow-x:auto;overflow-y:hidden;padding:0}
  .railfoot{padding:0;border:0}
  .theme a span{display:none}
  .theme a{width:28px}
  .brand small{display:none}
  .navgroup{margin:0;display:flex;gap:2px}
  .navgroup h4{display:none}
  .nav .n{display:none}
  .top{position:static;padding:var(--s3) var(--s4)}
  .top h1{width:100%}
  .content{padding:var(--s3) var(--s3) var(--s5)}
  .paused{margin:var(--s3) var(--s3) 0}
  .head,.sect{padding:var(--s3) var(--s4)}
  .tools{width:100%}
  .search{flex:1 1 100%}
  .search input{width:100%}
  .hide-sm{display:none}
  .trace{--labw:44%;--pad:52px;--top:0px}
  .d1 .tr-lab{padding-left:24px}
  .d2 .tr-lab{padding-left:40px}
  .d2 .tr-guide{left:30px}
  .d1 .tr-guide{left:12px}
  .d2 .tr-guide::before{left:-18px}
  .caret{left:8px}
  .trace:is(:has(.sel:checked:not(#sel-none)),:not(:has(.sel:checked)):has(.tgt:target)) .tr-wf{--labw:44%}
  .pane{position:fixed;z-index:20;top:auto;left:0;right:0;bottom:0;width:auto;max-height:62vh;contain:none;overflow:auto;border-left:0;border-radius:var(--r-lg) var(--r-lg) 0 0;border-top:2px solid var(--accent);box-shadow:0 -8px 24px rgba(16,32,51,.25)}
  .pn-in{position:static;max-height:62vh}
  .tr-lab .desc{display:none}
  .tr-ticks span.mid{display:none}
  .tr-head,.tr-filters,.tr-flags{padding-left:var(--s4);padding-right:var(--s4)}
  .tr-stats{gap:var(--s2) var(--s4)}
  .cut{max-width:34ch}
}
''';
