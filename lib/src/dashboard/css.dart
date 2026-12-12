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
  .cut{max-width:34ch}
}
''';
