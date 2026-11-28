// Genera le pagine statiche della piattaforma Uniqaia dai modelli in _src/tpl, in due versioni:
//   1. /show/…   sul sito live.gemsandjewelrytechlab.com (GitHub Pages di questo repository)
//   2. /uniqaia/ pronta per il dominio uniqaia.com (Cloudflare Pages con cartella di output "uniqaia", oppure un repository a sé)
// Uso:  node show/_src/build.mjs            usa i dati salvati in _src/data.json
//       node show/_src/build.mjs --fetch    prima scarica i dati pubblici da Supabase (venditori, dirette, pezzi, foto) e li salva
// Le pagine di ogni diretta e la vetrina vengono generate con il contenuto già nell'HTML (condivisione social, motori di ricerca);
// il JavaScript poi le tiene aggiornate in tempo reale.
import fs from "node:fs";
import path from "node:path";
import crypto from "node:crypto";
import { createRequire } from "node:module";

const HERE = path.dirname(new URL(import.meta.url).pathname);
const ROOT = path.resolve(HERE, "..", "..");         // radice del repository
// Vetrina dimostrativa: gioiellieri, dirette e prezzi sono di esempio.
// Al lancio con i gioiellieri veri: mettere DEMO = false (toglie noindex, riapre robots.txt e nasconde la riga in fondo alle pagine).
const DEMO = false;   // spenta il 9/11/2026 (Elena, LEG-005 punto 16): niente più riga «Vetrina dimostrativa», sito indicizzabile
const DEMO_META = DEMO ? '<meta name="robots" content="noindex,nofollow">' : "";
// 28/11 · The Private Salon (fase 1, anteprima sul ramo anteprima/private-salon): spento finché Elena non dà l'OK.
// Con UQ_SALON=1 genera /salon/ (invitate e hostess), /private-salon/ (presentazione), /<slug>/salon/ (seller) e i ganci in home, /join, /me e pannello.
// Anche acceso, le funzioni del database rispondono «salon off» finché app_config PRIVATE_SALON_ON non è 'true'.
const SALON_ON = process.env.UQ_SALON === "1";
const DEMO_NOTE = DEMO ? '<p class="demo"><b>Demo</b><span data-t="demoNote">Vetrina dimostrativa: gioiellieri, dirette e prezzi sono esempi. Le dirette vere partono con i gioiellieri selezionati.</span></p>' : "";

const common = {
  SUPABASE_URL: "https://itoxzepuukyvdxxtfetf.supabase.co",
  SUPABASE_KEY: "sb_publishable_Y6m8EWUZt97nSTmYBsRwYg_Fnzidatk",
  TOKEN_BASE: "https://itoxzepuukyvdxxtfetf.supabase.co/functions/v1/live",
  NAME: "Uniqaia",
};
// Pagine di categoria (8/11, Elena): slug della categoria nel database -> indirizzo <prefix>/c/<pagina>/.
// Si aggiungono una alla volta, dopo l'approvazione di Elena. Testi in tpl/t.txt, chiave catPage.
const CATPAGES = { "nuovi-talenti": "independent-designers", "fatto-a-mano": "the-gem-room", "gioielli-indiani": "collection", "perle": "pearls-corals", "gemme-di-colore": "specials", "made-in-italy": "the-classics", "vintage": "vintage" };
const CATVAR = 'var CATPAGES = {}, PAGECAT = "";';
function catPageDoc(t, html, cat, page) {
  const P = t.prefix, TJ = JSON.parse(parts.T), HOMEC = JSON.parse(tpl("vetrina.html").match(/var HOME = (\{.*\});/)[1]).cats, name = HOMEC[cat] || cat;
  const url = `${t.site}${P}/c/${page}/`, title = `${name} · Uniqaia`;
  const desc = [TJ.it, TJ.en].map((x) => (x.trustCats[cat] || [])[0]).filter(Boolean).join(" ");
  const out = html
    .replace(/<title>[^<]*<\/title>/, `<title>${H(title)}</title>`)
    .replace(/(<meta property="og:title" content=")[^"]*(")/, `$1${H(title)}$2`)
    .replace(/(<meta property="og:url" content=")[^"]*(")/, `$1${H(url)}$2`)
    .replace(/(<meta property="og:description" content=")[^"]*(")/, `$1${H(desc)}$2`)
    .replace(/(<meta name="description" content=")[^"]*(")/, `$1${H(desc)}$2`)
    .replace('<body class="vetrina">', '<body class="vetrina catpage">')
    .replace('<section id="week" class="week">', '<section id="week" class="week" hidden>')
    .replace('<section id="live">', '<section id="live" hidden>')
    .replace('<section id="soon">', '<section id="soon" hidden>');
  if (!out.includes('class="vetrina catpage"')) throw new Error("pagina categoria: <body> non trovato");
  return out;
}

// Regola di Elena (12/11/2026) per tutti i caroselli con eventi: ordine cronologico e countdown funzionante.
// Per questo ogni evento in HOME.sub (vetrina.html) deve avere «until» (AAAA-MM-GG) e, se c'è, «start» (AAAA-MM-GGTHH:MM, stesso giorno):
// senza, la generazione delle pagine si ferma qui, prima di pubblicare un evento senza data.
{
  const HSUB = JSON.parse(fs.readFileSync(path.join(HERE, "tpl", "vetrina.html"), "utf8").match(/var HOME = (\{.*\});/)[1]).sub || {};
  const bad = [];
  for (const [k, s] of Object.entries(HSUB)) {
    if (!/^\d{4}-\d{2}-\d{2}$/.test(s.until || "") || isNaN(Date.parse(s.until))) bad.push(`${k}: manca «until» (AAAA-MM-GG)`);
    if (s.start != null && !(new RegExp("^" + (s.until || "x") + "T\\d{2}:\\d{2}$").test(s.start))) bad.push(`${k}: «start» deve essere «${s.until || "AAAA-MM-GG"}THH:MM»`);
  }
  if (bad.length) throw new Error("Eventi del carosello senza date valide (HOME.sub in vetrina.html):\n- " + bad.join("\n- "));
}
const TARGETS = [
  { out: path.join(ROOT, "show"), notFound: path.join(ROOT, "404.html"), site: "https://live.gemsandjewelrytechlab.com", prefix: "/show" },
  { out: path.join(ROOT, "uniqaia"), notFound: path.join(ROOT, "uniqaia", "404.html"), site: "https://uniqaia.com", prefix: "" },
];
const LOC = { it: "it-IT", en: "en-GB", fr: "fr-FR", ar: "ar-AE-u-nu-latn", ru: "ru-RU" };

const tpl = (n) => fs.readFileSync(path.join(HERE, "tpl", n), "utf8");
const parts = { HEAD: tpl("head.txt"), CSS: tpl("css.txt"), LKJS: tpl("lkjs.txt"), ART: tpl("art.txt"), T: tpl("t.txt"),
  // 28/11: testi del Private Salon (5 lingue) e generatore di QR code (vedi qr.js)
  SALONT: tpl("salon.txt"), QR: fs.readFileSync(path.join(HERE, "qr.js"), "utf8"),
  // 15/11: crescita dell'audience (Remind Me, accesso spettatori, Share, referral), vedi growth.js
  GROWTH: fs.readFileSync(path.join(HERE, "growth.js"), "utf8"),
  // The Jeweler's Wheel: pop-up di benvenuto della pagina /join (script autonomo, vedi wheel.js)
  WHEEL: fs.readFileSync(path.join(HERE, "wheel.js"), "utf8"),
  // Avatar di Elena che spiega l'ingresso nella pagina /join (vedi avatar.js); i testi stanno in avatar-copione.json,
  // le misure dell'immagine in avatar-geometria.json (lo scrive ops/avatar/prepara-livelli.py) e, per la figura a mani
  // libere, in avatar-geometria-libera.json (ops/avatar/prepara-livelli-libera.py)
  AVATAR: fs.readFileSync(path.join(HERE, "avatar.js"), "utf8").replace("/*COPIONE*/{}", () => JSON.stringify(Object.fromEntries(Object.entries(JSON.parse(fs.readFileSync(path.join(HERE, "avatar-copione.json"), "utf8"))).filter(([k]) => !k.startsWith("_")))))
    .replace("/*GEOMETRIA*/null", () => JSON.stringify(Object.fromEntries(Object.entries(JSON.parse(fs.readFileSync(path.join(HERE, "avatar-geometria.json"), "utf8"))).filter(([k]) => !k.startsWith("_")))))
    // seconda figura, a mani libere (ops/avatar/prepara-livelli-libera.py)
    .replace("/*GEOMETRIA_LIBERA*/null", () => JSON.stringify(Object.fromEntries(Object.entries(JSON.parse(fs.readFileSync(path.join(HERE, "avatar-geometria-libera.json"), "utf8"))).filter(([k]) => !k.startsWith("_"))))) };
const ART = JSON.parse(parts.ART), T = JSON.parse(parts.T);
const { landingBody } = createRequire(import.meta.url)("./landing-body.js");
const LANDING_JS = fs.readFileSync(path.join(HERE, "landing-body.js"), "utf8").replace(/if \(typeof module[^\n]*\n?/, "");
const esc = (s) => s.replace(/[/.]/g, "\\$&"); // per le espressioni regolari nel JS generato
const H = (s) => String(s == null ? "" : s).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));

// ---------- dati pubblici (snapshot in _src/data.json)
const DATA_FILE = path.join(HERE, "data.json");
async function fetchData() {
  const get = async (q) => {
    const r = await fetch(common.SUPABASE_URL + "/rest/v1/" + q, { headers: { apikey: common.SUPABASE_KEY, Authorization: "Bearer " + common.SUPABASE_KEY } });
    if (!r.ok) throw new Error(q + ": " + r.status + " " + (await r.text()));
    return r.json();
  };
  const since = new Date(Date.now() - 90 * 86400000).toISOString();
  const data = {
    jewelers: await get("jewelers?select=id,slug,name,city,country,kind,tagline,tagline_i18n,categories,website,shop_url&is_public=eq.true&order=created_at"),
    categories: await get("categories?select=slug,position,name_i18n,art&active=eq.true&order=position"),
    shows: await get("shows?select=id,jeweler_id,slug,title,title_i18n,description_i18n,description,scheduled_at,status,lang,likes,categories,price_range,current_piece_id&visibility=eq.public&scheduled_at=gte." + since + "&order=scheduled_at.desc&limit=400"),
    pieces: await get("pieces?select=id,show_id,position,name,name_i18n,caption,caption_i18n,short,art,price_cents,currency,buy_url&order=position"),
    covers: await get("show_covers?select=show_id,data"),
    photos: await get("piece_photos?select=piece_id,data"),
    highlights: await get("highlights?select=id,position,title_i18n,subtitle_i18n,link,image,video_url&order=position"),
    // Dichiarazioni del venditore: vanno mostrate accanto al gioiello, attribuite a lui.
    declarations: await get("piece_declaration_current?select=piece_id,stones,treatments,origin,metal,certificate"),
  };
  fs.writeFileSync(DATA_FILE, JSON.stringify(data));
  console.log("dati scaricati:", data.jewelers.length, "venditori,", data.shows.length, "dirette,", data.pieces.length, "pezzi,", data.photos.length, "foto");
  return data;
}
let DATA = { jewelers: [], categories: [], shows: [], pieces: [], covers: [], photos: [], highlights: [], declarations: [] };
if (process.argv.includes("--fetch")) DATA = await fetchData();
else if (fs.existsSync(DATA_FILE)) DATA = JSON.parse(fs.readFileSync(DATA_FILE, "utf8"));
const sellers = DATA.jewelers.map((j) => j.slug).filter((s) => /^[a-z0-9-]{2,40}$/.test(s));
// categorie attive per il modulo di candidatura (solo slug e nomi)
parts.CATS = JSON.stringify((DATA.categories || []).map((c) => ({ slug: c.slug, name_i18n: c.name_i18n })));
const jById = Object.fromEntries(DATA.jewelers.map((j) => [j.id, j]));
// Seller dimostrativi (9/11/2026, Elena, LEG-005 punto 16): spariscono dalla vetrina pubblica (home, categorie, negozi, sitemap)
// prima che i social portino pubblico vero. Le loro pagine restano, non collegate e con noindex, solo per i collaudi di Nikita.
const DEMO_SELLERS = ["rossi", "ferri", "lombardi", "marchetti", "pietrerare"];
const PUB = DATA.jewelers.filter((j) => !DEMO_SELLERS.includes(j.slug));
const pubById = Object.fromEntries(PUB.map((j) => [j.id, j]));
const NOINDEX = '<meta name="robots" content="noindex,nofollow">';
const noindex = (doc) => doc.includes(NOINDEX) ? doc : doc.replace("</title>", "</title>" + NOINDEX);
const piecesByShow = {}; for (const p of DATA.pieces) (piecesByShow[p.show_id] = piecesByShow[p.show_id] || []).push(p);
const coverByShow = Object.fromEntries(DATA.covers.map((c) => [c.show_id, c.data]));
const photoByPiece = Object.fromEntries(DATA.photos.map((p) => [p.piece_id, p.data]));

// Immagini da base64 a file (copertine delle dirette e foto dei pezzi), nella cartella img condivisa
const IMG = path.join(ROOT, "show", "img");
// 8/11, Elena: chi ha l'app (PWA) deve vedere subito le foto nuove. Versione delle foto editoriali (riquadri, pagine, slide):
// cambia solo quando cambia una di quelle foto; va negli indirizzi (?v=) e nel nome della cache del service worker.
const IMGV = (() => { const h = crypto.createHash("sha1"); for (const d of ["tiles", "cat", "slides"]) { const dir = path.join(IMG, d); if (!fs.existsSync(dir)) continue; for (const f of fs.readdirSync(dir).sort()) { h.update(d + "/" + f); h.update(fs.readFileSync(path.join(dir, f))); } } return h.digest("hex").slice(0, 8); })();
const vimgHtml = (html) => html.replace(/(\/img\/(?:tiles|cat|slides)\/[A-Za-z0-9._-]+\.(?:jpg|jpeg|png|webp))(?=["')\s])/g, `$1?v=${IMGV}`);
function writeImage(sub, id, dataUrl) {
  const m = /^data:image\/jpeg;base64,(.+)$/.exec(dataUrl || ""); if (!m) return null;
  fs.mkdirSync(path.join(IMG, sub), { recursive: true });
  const rel = sub + "/" + id + ".jpg"; fs.writeFileSync(path.join(IMG, rel), Buffer.from(m[1], "base64"));
  return rel;
}
const coverFile = {}; for (const [id, d] of Object.entries(coverByShow)) { const f = writeImage("shows", id, d); if (f) coverFile[id] = f; }
function coverSrc(t, P, id) { return coverFile[id] ? `${t.site}${P}/img/${coverFile[id]}` : (/^https?:/.test(coverByShow[id] || "") ? coverByShow[id] : ""); }
const photoFile = {}; for (const [id, d] of Object.entries(photoByPiece)) { const f = writeImage("pieces", id, d); if (f) photoFile[id] = f; }
const hlFile = {}; for (const h of (DATA.highlights || [])) { if (h.image) { const f = writeImage("slides", h.id, h.image); if (f) hlFile[h.id] = f; } }

// 28/11 · The Private Salon: solo le chiavi che servono a ogni pagina
const SALONT = JSON.parse(parts.SALONT);
const salonPick = (keys) => Object.fromEntries(Object.entries(SALONT).map(([l, m]) => [l, Object.fromEntries(keys.map((k) => [k, m[k]]))]));
function salonHome(t) {
  const R = t.site + t.prefix + "/", S = salonPick(["hmT", "hmL", "hmLive", "hmLiveL", "hmLiveCta", "brand", "hmSalonL", "hmSalonCta", "welLine"]);
  return `<style>.shome{border-top:1px solid var(--line);margin-top:26px;padding-top:22px}.shome h2{font-family:var(--display);font-weight:400;font-size:clamp(28px,5vw,40px);margin:0 0 6px}
.shome>p{color:var(--muted);margin:0 0 16px;font-size:15px}.shome .g2{display:grid;grid-template-columns:repeat(auto-fit,minmax(260px,1fr));gap:14px}
.shome .g2>a{display:block;border:1px solid var(--line);border-radius:20px;padding:20px;text-decoration:none;color:inherit;background:var(--paper)}.shome .g2>a.sal{background:#F8F2EB;border-color:#E6D8C3}
.shome b{display:block;font-family:var(--display);font-weight:400;font-size:24px;margin:0 0 6px}.shome small{display:block;color:var(--muted);font-size:14.5px;line-height:1.5;margin:0 0 12px}
.shome .go{font-weight:600;font-size:14px;color:var(--gold-ink)}.wsalon{text-align:center;margin:6px 0 0;font-size:13px}.wsalon a{color:inherit}</style>
<script>(function(){
  var S = ${JSON.stringify(S)}, R = ${JSON.stringify(R)};
  var L = function(){ var l = document.documentElement.lang; return S[l] ? l : "en"; };
  var esc = function(s){ return String(s == null ? "" : s).replace(/[&<>"']/g, function(c){ return { "&":"&amp;", "<":"&lt;", ">":"&gt;", '"':"&quot;", "'":"&#39;" }[c]; }); };
  function draw(){ var l = L(), s = S[l], c = document.getElementById("cta"), x = document.getElementById("salonHome"); if (!c) return;
    if (!x) { x = document.createElement("section"); x.id = "salonHome"; x.className = "shome"; c.parentNode.insertBefore(x, c); }
    x.innerHTML = '<h2>' + esc(s.hmT) + '</h2><p>' + esc(s.hmL) + '</p><div class="g2"><a href="#live"><b>' + esc(s.hmLive) + '</b><small>' + esc(s.hmLiveL) + '</small><span class="go">' + esc(s.hmLiveCta) + ' →</span></a>'
      + '<a class="sal" href="' + R + 'private-salon/?lang=' + l + '"><b>' + esc(s.brand) + '</b><small>' + esc(s.hmSalonL) + '</small><span class="go">' + esc(s.hmSalonCta) + ' →</span></a></div>'; }
  function wel(){ var w = document.getElementById("welcome"); if (!w || w.hidden || w.querySelector(".wsalon")) return; var f = w.querySelector(".wfoot"); if (!f) return;
    var p = document.createElement("p"), l = L(); p.className = "wsalon"; p.innerHTML = '<a href="' + R + 'private-salon/?lang=' + l + '">' + esc(S[l].welLine) + ' →</a>'; f.parentNode.insertBefore(p, f.nextSibling); }
  draw(); new MutationObserver(draw).observe(document.documentElement, { attributes: true, attributeFilter: ["lang"] });
  var w = document.getElementById("welcome"); if (w) new MutationObserver(wel).observe(w, { childList: true, attributes: true, attributeFilter: ["hidden"] }); wel();
})();</script>`;
}
const beforeBodyEnd = (doc, add) => { const i = doc.lastIndexOf("</body>"); return doc.slice(0, i) + add + doc.slice(i); };

function render(t, name, runtime) {
  const cfg = { ...common, SITE: t.site };
  const P = t.prefix; // "" oppure "/show"
  const OG = {
    vetrina: { title: "Uniqaia · Fine Jewelry & Gemstones · Social Live Shopping", desc: "Dirette di gioiellerie e Commercianti di Pietre Preziose selezionati. Gemmologa in diretta su richiesta. Live shows from selected jewellers and gem dealers. Gemologist live on request.", url: cfg.SITE + P + "/" },
    join: { title: "Uniqaia · Trasmetti con noi · Go live with us", desc: "La piattaforma di live show per gioiellerie e Commercianti di Pietre Preziose. The live-show platform for jewellers and gem dealers.", url: cfg.SITE + P + "/join/" },
    viewer: { title: "Uniqaia · Live show", desc: "Gioielli e gemme dal vivo. Gemmologa in diretta su richiesta. Jewellery and gems live. Gemologist live on request.", url: "" },
    panel: { title: "Uniqaia · Pannello", desc: "Pannello riservato ai venditori.", url: "" },
    me: { title: "Uniqaia · My account", desc: "Your saved lives, reminders and invitations on Uniqaia.", url: "" },
    salon: { title: "Uniqaia · The Private Salon", desc: "A private jewelry evening, by invitation.", url: "" },
    "salon-landing": { title: "Uniqaia · The Private Salon", desc: "Your home. Your friends. Extraordinary jewelry. La tua casa. Le tue amiche. Gioielli straordinari.", url: cfg.SITE + P + "/private-salon/" },
    "salon-seller": { title: "Uniqaia · Private Salon", desc: "Riservato ai venditori.", url: "" },
    profile: { title: "Uniqaia · Scheda del venditore", desc: "Gioielleria o Commerciante di Pietre Preziose selezionato su Uniqaia: specialità, dirette in programma, come acquistare.", url: "" },
  };
  let b = tpl(name + ".html");
  for (const [k, v] of Object.entries(parts)) b = b.split(`{{${k}}}`).join(v);
  // Valori di runtime calcolati nel browser (slug dall'indirizzo, token dalla query string)
  b = b.split('"lang":"{{LANG}}"').join('"lang":(Q.get("lang")||"").toLowerCase()');
  b = b.split('"slug":"{{SLUG}}"').join('"slug":SLUG');
  b = b.split('"showId":"{{SHOWID}}"').join('"showId":(/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(Q.get("s")||"")?Q.get("s"):"")');
  b = b.split('"tokenUrl":"{{TOKENURL}}"').join('"tokenUrl":' + JSON.stringify(cfg.TOKEN_BASE + "/") + '+SLUG+"/token"');
  b = b.split('"token":"{{TOKEN}}"').join('"token":(Q.get(' + JSON.stringify(runtime.tokenParam || "t") + ')||"").replace(/[^a-f0-9]/g,"").slice(0,64)');
  b = b.split("var CFG = {").join('var Q = new URLSearchParams(location.search), SLUG = (location.pathname.match(/^' + esc(P) + '\\/([a-z0-9-]{2,40})(?:\\/|$)/) || [])[1] || "";\n  var CFG = {');
  // Indirizzi del sito: <prefix>/... al posto di /live/...
  const rep = [
    ['"/live/" + CFG.slug + "/salon/?k="', '"' + P + '/" + CFG.slug + "/salon/?k="'],   // 28/11: pannello → Private Salon
    ['"/live/" + R.slug + "?s="', '"' + P + '/" + R.slug + "/?s="'],   // Raid (viewer.html)
    ['"/live/" + j.slug + "/" + s.slug + (lang', '"' + P + '/" + j.slug + "/" + s.slug + (lang'],
    ['"/live/" + CFG.slug + "/" + s.slug + (lang', '"' + P + '/" + CFG.slug + "/" + s.slug + (lang'],
    ['"/live/" + CFG.slug + "/profile?lang="', '"' + P + '/" + CFG.slug + "/profile/?lang="'],
    ["'/live/' + CFG.slug + '/profile?lang='", "'" + P + "/' + CFG.slug + '/profile/?lang='"],
    ['"/live/" + CFG.slug + "/profile"', '"' + P + '/" + CFG.slug + "/profile/"'],
    ['"/live/" + CFG.slug + "/" + s.slug + "?lang="', '"' + P + '/" + CFG.slug + "/" + s.slug + "/?lang="'],
    ['"/live/" + CFG.slug + "/" + state.show.slug', '"' + P + '/" + CFG.slug + "/" + state.show.slug + "/"'],
    ['"/live/" + CFG.slug + "/" + s.slug', '"' + P + '/" + CFG.slug + "/" + s.slug + "/"'],
    ['"/live/" + CFG.slug + "?s="', '"' + P + '/" + CFG.slug + "/?s="'],
    ['"/live/" + CFG.slug + "?lang="', '"' + P + '/" + CFG.slug + "/?lang="'],
    ['"/live/" + j.slug + "/profile?lang="', '"' + P + '/" + j.slug + "/profile/?lang="'],
    ['"/live/" + j.slug + "/" + s.slug + "?lang="', '"' + P + '/" + j.slug + "/" + s.slug + "/?lang="'],
    ['"/live/" + l.slice(7) + "/profile?lang="', '"' + P + '/" + l.slice(7) + "/profile/?lang="'],
    ['"/live")', '"' + P + '/")'],
    ['"/live";', '"' + P + '/";'],
    ['"/live?c="', '"' + P + '/?c="'],
    ['"/live/c/"', '"' + P + '/c/"'],
    ["'/live?c='", "'" + P + "/?c='"],
    ['"/live?lang="', '"' + P + '/?lang="'],
    ["'/live?lang='", "'" + P + "/?lang='"],
    ['"/live/" + CFG.slug', '"' + P + '/" + CFG.slug + "/"'],
    ['"/live/" + j.slug + "?s="', '"' + P + '/" + j.slug + "/?s="'],
    ['"/live/" + j.slug + "?lang="', '"' + P + '/" + j.slug + "/?lang="'],
    ['"/live/" + j.slug + "/panel?k="', '"' + P + '/" + j.slug + "/panel/?k="'],
    ['"/live/" + sl + "/panel?k="', '"' + P + '/" + sl + "/panel/?k="'],
    ['"/live/" + sl)', '"' + P + '/" + sl + "/")'],
    ["' · /live/' + esc(j.slug)", "' · " + P + "/' + esc(j.slug) + '/'"],
    ["/live/join?lang=", P + "/join/?lang="],
    ['{{BASE}}/live/join"', "{{BASE}}" + P + '/join/"'],
    ['{{BASE}}/live/me"', "{{BASE}}" + P + '/me/"'],
    ['"/live/me?lang="', '"' + P + '/me/?lang="'],
    ['{{BASE}}/live"', "{{BASE}}" + P + '/"'],
    ["{{BASE}}/live'", "{{BASE}}" + P + "/'"],
    ['/live">', P + '/">'],
    ['href="/show/img/', 'href="' + P + '/img/'],
  ];
  for (const [a, c] of rep) b = b.split(a).join(c);
  // Anteprima per WhatsApp, Instagram, LinkedIn… (Open Graph)
  const og = OG[name] || OG.viewer;
  const ogTags = '<meta property="og:type" content="website"><meta property="og:site_name" content="' + cfg.NAME + '"><meta property="og:title" content="' + og.title + '"><meta property="og:description" content="' + og.desc + '">' +
    (og.url ? '<meta property="og:url" content="' + og.url + '">' : '') +
    '<meta property="og:image" content="' + cfg.SITE + P + '/img/uniqaia-og.jpg"><meta property="og:image:width" content="1200"><meta property="og:image:height" content="630"><meta name="twitter:card" content="summary_large_image"><meta name="description" content="' + og.desc + '">';
  b = b.split('"/show/img/').join('"' + P + '/img/');
  const PWA = '<link rel="manifest" href="' + P + '/manifest.webmanifest"><meta name="apple-mobile-web-app-capable" content="yes"><meta name="mobile-web-app-capable" content="yes"><meta name="apple-mobile-web-app-title" content="Uniqaia"><meta name="apple-mobile-web-app-status-bar-style" content="default">';
  const SW = '<script>if("serviceWorker" in navigator)addEventListener("load",function(){navigator.serviceWorker.register("' + P + '/sw.js").catch(function(){})});</scr' + 'ipt>';
  b = b.replace("</title>", "</title>" + DEMO_META + PWA + ogTags);
  if (b.includes("</body>")) b = b.replace("</body>", SW + "</body>");
  if (DEMO_NOTE) b = b.replace("</footer>", "</footer>" + DEMO_NOTE);
  const vars = { URL: cfg.SUPABASE_URL, KEY: cfg.SUPABASE_KEY, BASE: cfg.SITE, NAME: cfg.NAME, LANG: "en" };
  for (const [k, v] of Object.entries(vars)) b = b.split(`{{${k}}}`).join(v);
  const left = b.match(/\{\{[A-Z]+\}\}/g);
  if (left) throw new Error(name + ": segnaposto non risolti " + left.join(","));
  const live = b.split(cfg.TOKEN_BASE).join("").match(/[^/]\/live[/"'?]/g);
  if (live) throw new Error(name + ": restano indirizzi /live: " + live.join(" "));
  if (P === "" && b.includes("/show/")) throw new Error(name + ": resta un indirizzo /show/ nella versione per il dominio");
  return b;
}

// ---------- pagina pubblica di una diretta (prerender) e sua versione "dinamica" per le dirette non ancora generate
function landingDoc(t, body, lang, extraHead, bodyAttrs, langRow) {
  const P = t.prefix;
  const head = parts.HEAD.split('href="/show/img/').join('href="' + P + '/img/');
  return `<!doctype html><html lang="${lang}" dir="${lang === "ar" ? "rtl" : "ltr"}"><head>${head}<title>${H(body.title)} · ${common.NAME}</title>${DEMO_META}<link rel="manifest" href="${P}/manifest.webmanifest"><meta name="apple-mobile-web-app-capable" content="yes"><meta name="mobile-web-app-capable" content="yes"><meta name="apple-mobile-web-app-title" content="Uniqaia"><meta name="apple-mobile-web-app-status-bar-style" content="default">${extraHead}<style>${parts.CSS}</style></head>
<body class="vetrina"${bodyAttrs || ""}>
<header class="topv wrap"><div class="col"><div class="brand"><a class="logo" href="${t.site}${P}/?lang=${lang}" aria-label="${common.NAME}">${tpl("vetrina.html").match(/<a class="logo"[^>]*>([\s\S]*?)<\/a>/)[1]}</a><small><span class="tl1">${H(T[lang].tagLine || T[lang].tag)}</span><span class="tl2">${H((T[lang].tagSocial || [])[0] || "")}<b class="tlive">${H((T[lang].tagSocial || [])[1] || "")}</b>${H((T[lang].tagSocial || [])[2] || "")}</span></small></div>${langRow || ""}</div></header>
<main class="wrap"><div class="col" id="page">${body.html}</div></main>
<footer class="wrap"><div class="uqf"><p class="uqf-id"><span class="uqf-brand">UNIQAIA</span><span>${H(T[lang].footVat)}</span><a href="mailto:seller@uniqaia.com">seller@uniqaia.com</a></p><nav class="uqf-links"><a href="https://uniqaia.com/privacy/">${H(T[lang].lgPrivacy)}</a><a href="https://uniqaia.com/condizioni/">${H(T[lang].lgSeller)}</a><a href="https://uniqaia.com/termini/">${H(T[lang].lgTerms)}</a><a href="https://uniqaia.com/note-legali/">${H(T[lang].lgNotes)}</a></nav><p class="uqf-note">${H(T[lang].lgCookies)}</p></div></footer>${DEMO_NOTE}
<script>
(function(){
  // ora locale del visitatore e stato aggiornato (in diretta / terminata)
  Array.prototype.forEach.call(document.querySelectorAll("time[datetime]"), function(el){ try { el.textContent = new Intl.DateTimeFormat(navigator.language, { weekday:"long", day:"numeric", month:"long", hour:"2-digit", minute:"2-digit" }).format(new Date(el.getAttribute("datetime"))); } catch(e){} });
  var id = document.body.getAttribute("data-show"); if (!id) return;
  fetch(${JSON.stringify(common.SUPABASE_URL + "/rest/v1/shows?select=status,likes&id=eq.")} + id, { headers: { apikey: ${JSON.stringify(common.SUPABASE_KEY)} } }).then(function(r){ return r.json(); }).then(function(rows){
    var s = rows && rows[0]; if (!s) return; var L = document.getElementById("lStatus"), J = document.getElementById("lJoin"), t = ${JSON.stringify({ live: T[lang].live, ended: T[lang].ended, soon: T[lang].soon, liveNow: T[lang].liveNow, join2: T[lang].join2, interest: T[lang].interest })};
    if (L){ L.className = "lbl" + (s.status === "live" ? "" : " off"); L.innerHTML = "<i></i>" + (s.status === "live" ? t.live : (s.status === "ended" ? t.ended : t.soon)); }
    if (J) J.textContent = s.status === "live" ? t.liveNow : (s.status === "ended" ? t.interest : t.join2);
  }).catch(function(){});
})();
</script>
<script>${parts.GROWTH}</script>
<script>
(function(){
  // 15/11 (brief di Elena): «Remind Me», numero degli interessati e Share sulla pagina della diretta
  var sb = window.supabase && window.supabase.createClient(${JSON.stringify(common.SUPABASE_URL)}, ${JSON.stringify(common.SUPABASE_KEY)}); if (!sb || !window.UQG) return;
  UQG.init(sb, { lang: document.documentElement.lang || "en" });
  window.UQMount = function(){
    UQG.setLang(document.documentElement.lang || "en");
    var r = document.querySelector("[data-lremind]"), sh = document.querySelector("[data-lshare]"), c = document.querySelector("[data-lcount]");
    var id = r ? r.getAttribute("data-lremind") : (sh ? sh.getAttribute("data-lshare") : ""); if (!id) return;
    if (r) r.replaceWith(UQG.bell("show", id));
    if (c) { var n = UQG.count("show", id); n.className += " hint"; c.replaceWith(n); }
    if (sh) { var h = document.querySelector("h1"); sh.replaceWith(UQG.shareBtn({ kind: "show", id: id, url: location.origin + location.pathname, title: ((h && h.textContent) || document.title) + " · Uniqaia" })); }
    UQG.load("show", [id]); UQG.visit("show", id);
  };
  UQMount();
})();
</script>
<script>if("serviceWorker" in navigator)addEventListener("load",function(){navigator.serviceWorker.register("${P}/sw.js").catch(function(){})});</script>
</body></html>`;
}
// 15/11/2026 (Elena): l'inglese è la lingua principale. Alla radice delle pagine delle dirette c'è l'inglese; le altre lingue in /<lingua>/.
const DEF = "en";
const LANGS = ["en", "it", "fr", "ar", "ru"];
function landingFor(t, s, lang = DEF) {
  const j = jById[s.jeweler_id]; if (!j || !s.slug) return null;
  if (!T[lang]) lang = DEF;
  const P = t.prefix;
  const photoUrls = {}; for (const p of piecesByShow[s.id] || []) if (photoFile[p.id]) photoUrls[p.id] = t.site + P + "/img/" + photoFile[p.id];
  const home = `${t.site}${P}/${j.slug}/${s.slug}/`;
  const self = lang === DEF ? home : `${home}${lang}/`;
  const alt = LANGS.map((l) => `<link rel="alternate" hreflang="${l}" href="${l === DEF ? home : home + l + "/"}">`).join("") + `<link rel="alternate" hreflang="x-default" href="${home}">`;
  const declMap = {}; for (const x of DATA.declarations || []) declMap[x.piece_id] = x;
  const body = landingBody({ site: t.site, prefix: P, lang, show: s, jeweler: j, pieces: piecesByShow[s.id] || [], cats: DATA.categories, coverUrl: coverSrc(t, P, s.id), photoUrls, declarations: declMap, art: ART, t: T[lang], loc: LOC[lang] });
  const image = body.image || t.site + P + "/img/uniqaia-og.jpg";
  const ld = { "@context": "https://schema.org", "@type": "Event", name: body.title, description: body.desc, startDate: body.start, endDate: new Date(new Date(body.start).getTime() + 3600000).toISOString(), eventAttendanceMode: "https://schema.org/OnlineEventAttendanceMode", eventStatus: body.ended ? "https://schema.org/EventScheduled" : "https://schema.org/EventScheduled", location: { "@type": "VirtualLocation", url: body.viewerUrl }, organizer: { "@type": "Organization", name: j.name, url: t.site + P + "/" + j.slug + "/profile/" }, image: [image], inLanguage: lang, isAccessibleForFree: true, url: body.url };
  body.url = self;
  const extra = alt + '<meta name="description" content="' + H(body.desc) + '"><link rel="canonical" href="' + H(self) + '"><meta property="og:type" content="website"><meta property="og:site_name" content="' + common.NAME + '"><meta property="og:title" content="' + H(body.title) + '"><meta property="og:description" content="' + H(body.desc) + '"><meta property="og:url" content="' + H(body.url) + '"><meta property="og:image" content="' + H(image) + '"><meta name="twitter:card" content="summary_large_image"><script type="application/ld+json">' + JSON.stringify(ld).replace(/</g, "\\u003c") + '</script>';
  const langRow = '<nav class="langrow" aria-label="Lingua">' + LANGS.map((l) => `<a${l === lang ? ' class="on" aria-current="true"' : ""} hreflang="${l}" href="${l === DEF ? home : home + l + "/"}">${l.toUpperCase()}</a>`).join("") + '</nav>';
  return landingDoc(t, body, lang, extra, ' data-show="' + s.id + '"', langRow);
}
function landingFallback(t) {
  // Pagina generica: legge venditore e diretta dall'indirizzo e costruisce la pagina nel browser (per le dirette create dopo l'ultima generazione)
  const P = t.prefix;
  const body = { title: common.NAME, html: '<p class="hint" style="padding:40px 0">…</p>' };
  let doc = landingDoc(t, body, DEF, "", "");
  const js = `<script>
${LANDING_JS}
(function(){
  var m = location.pathname.match(/^${esc(P)}\\/([a-z0-9-]{2,40})\\/([a-z0-9-]{2,60})\\/?$/); if (!m) return;
  var U = ${JSON.stringify(common.SUPABASE_URL + "/rest/v1/")}, K = ${JSON.stringify(common.SUPABASE_KEY)}, TT = ${parts.T}, ART = ${parts.ART}, LOC = ${JSON.stringify(LOC)};
  function get(q){ return fetch(U + q, { headers: { apikey: K } }).then(function(r){ return r.json(); }); }
  get("jewelers?select=id,slug,name,city,country,kind,tagline,tagline_i18n,categories,website,shop_url&slug=eq." + m[1]).then(function(js){
    var j = js[0]; if (!j) return;
    return Promise.all([ get("shows?select=id,jeweler_id,slug,title,title_i18n,description_i18n,description,scheduled_at,status,lang,likes,categories,price_range&jeweler_id=eq." + j.id + "&slug=eq." + m[2]), get("categories?select=slug,position,name_i18n,art&active=eq.true&order=position") ]).then(function(r){
      var s = r[0][0]; if (!s) return;
      return Promise.all([ get("pieces?select=id,show_id,position,name,name_i18n,caption,caption_i18n,short,art,price_cents,currency,buy_url&show_id=eq." + s.id + "&order=position"), get("show_covers?select=show_id,data&show_id=eq." + s.id) ]).then(function(r2){
        var pieces = r2[0], ids = pieces.map(function(p){ return p.id; });
        return (ids.length ? get("piece_photos?select=piece_id,data&piece_id=in.(" + ids.join(",") + ")") : Promise.resolve([])).then(function(ph){
          var photoUrls = {}; ph.forEach(function(x){ photoUrls[x.piece_id] = x.data; });
          var q = (new URLSearchParams(location.search).get("lang") || "").toLowerCase(), st = ""; try { st = localStorage.getItem("vetrina-lang") || ""; } catch(e){}
          var lang = TT[q] ? q : (TT[st] ? st : (TT[s.lang] ? s.lang : "en"));
          var out = landingBody({ site: ${JSON.stringify(t.site)}, prefix: ${JSON.stringify(P)}, lang: lang, show: s, jeweler: j, pieces: pieces, cats: r[1], coverUrl: (r2[1][0] || {}).data || "", photoUrls: photoUrls, art: ART, t: TT[lang], loc: LOC[lang] });
          document.getElementById("page").innerHTML = out.html; document.title = out.title + " · " + ${JSON.stringify(common.NAME)}; document.documentElement.lang = lang; document.documentElement.dir = lang === "ar" ? "rtl" : "ltr"; if (window.UQMount) UQMount();
          Array.prototype.forEach.call(document.querySelectorAll("time[datetime]"), function(el){ try { el.textContent = new Intl.DateTimeFormat(navigator.language, { weekday:"long", day:"numeric", month:"long", hour:"2-digit", minute:"2-digit" }).format(new Date(el.getAttribute("datetime"))); } catch(e){} });
        });
      });
    });
  });
})();
</script>`;
  return doc.replace("</body></html>", js + "\n</body></html>");
}

// ---------- prerender della vetrina (contenuto nell'HTML per i motori di ricerca; il JS poi lo rigenera e lo tiene aggiornato)
function prerenderVetrina(t, html) {
  const P = t.prefix, lang = DEF, tt = T[lang];
  // stesse 6 categorie e 6 slide della home (elenco in tpl/vetrina.html, «var HOME»)
  const HOME = JSON.parse(tpl("vetrina.html").match(/var HOME = (\{.*\});/)[1]);
  const catName = (slug) => { const c = DATA.categories.find((x) => x.slug === slug); return c ? (c.name_i18n[lang] || slug) : slug; };
  const now = Date.now() - 12 * 3600000;
  const rows = DATA.shows.filter((s) => pubById[s.jeweler_id] && (s.status === "live" || (s.status === "scheduled" && new Date(s.scheduled_at).getTime() > now)));
  const card = (s) => {
    const j = jById[s.jeweler_id];
    const url = s.status === "live" ? `${t.site}${P}/${j.slug}/?s=${s.id}` : `${t.site}${P}/${j.slug}/${s.slug}/`;
    const when = new Intl.DateTimeFormat(LOC[lang], { weekday: "short", day: "numeric", month: "short", hour: "2-digit", minute: "2-digit", timeZone: "Europe/Rome" }).format(new Date(s.scheduled_at));
    const cvSrc = coverSrc(t, P, s.id); const img = cvSrc ? `<img class="cv" alt="" src="${cvSrc}">` : `<div class="art">${(piecesByShow[s.id] && piecesByShow[s.id][0] && ART[piecesByShow[s.id][0].art]) || ART.ring}</div>`;
    const label = [(s.lang || "").toUpperCase(), ...(s.categories || []).filter((c) => Object.hasOwn(HOME.cats, c)).slice(0, 2).map((c) => HOME.cats[c]), s.price_range].filter(Boolean).join(" · ");
    return `<a class="vcard" href="${url}"><div class="cover"><div class="ph"></div>${img}<span class="lbl${s.status === "live" ? "" : " off"}"><i></i>${H(s.status === "live" ? tt.live : tt.soon)}</span>${s.status === "live" ? "" : `<div class="when"><small>${H(when)}</small></div>`}<div class="ctitle"><small>${H(label)}</small>${H(s.title)}</div></div><div class="meta"><span class="av">${H(j.name.charAt(0).toUpperCase())}</span><span><b>${H(j.name)}<span class="chk">✓</span></b><small>${H(j.city || "")} · ${H(j.kind === "gems" ? tt.gems : tt.shop)}</small></span></div></a>`;
  };
  const live = rows.filter((s) => s.status === "live").map(card).join("");
  // carosello: slide in evidenza + dirette della settimana
  const i18n = (o) => (o || {})[lang] || (o || {}).en || (o || {}).it || "";
  const catArt = (slug) => { const c = DATA.categories.find((x) => x.slug === slug); return (c && ART[c.art]) || ART.ring; };
  const week = rows.filter((s) => s.status === "live" || new Date(s.scheduled_at).getTime() <= Date.now() + 7 * 86400000).sort((a, b) => (b.status === "live") - (a.status === "live") || new Date(a.scheduled_at) - new Date(b.scheduled_at));
  const MOTION = '<span class="grain"></span><span class="sheen"></span><span class="dust"><i style="inset-inline-start:8%;animation-duration:16s;animation-delay:0s"></i><i style="inset-inline-start:18%;animation-duration:21s;animation-delay:3s"></i><i style="inset-inline-start:27%;animation-duration:13s;animation-delay:6s"></i><i style="inset-inline-start:38%;animation-duration:19s;animation-delay:1.5s"></i><i style="inset-inline-start:46%;animation-duration:24s;animation-delay:8s"></i><i style="inset-inline-start:55%;animation-duration:15s;animation-delay:11s"></i><i style="inset-inline-start:64%;animation-duration:22s;animation-delay:4.5s"></i><i style="inset-inline-start:73%;animation-duration:18s;animation-delay:9.5s"></i><i style="inset-inline-start:84%;animation-duration:25s;animation-delay:13s"></i><i style="inset-inline-start:92%;animation-duration:17s;animation-delay:6.5s"></i></span><span class="sparks"><i style="top:21%;inset-inline-start:14%;animation-delay:0.2s"></i><i style="top:33%;inset-inline-start:72%;animation-delay:1.1s"></i><i style="top:15%;inset-inline-start:52%;animation-delay:2.0s"></i><i style="top:47%;inset-inline-start:30%;animation-delay:1.6s"></i><i style="top:26%;inset-inline-start:86%;animation-delay:0.7s"></i><i style="top:55%;inset-inline-start:62%;animation-delay:2.6s"></i></span>', MOTION_ART = '<span class="lights"><i></i><i></i></span><span class="halo"></span>';
  const slideMedia = (sl) => sl.video
    ? `<video class="cv" autoplay muted loop playsinline preload="metadata"${sl.img ? ` poster="${sl.img}"` : ""} src="${sl.video}"></video>`
    : (sl.img ? `<img class="cv" alt="" src="${sl.img}">` : `${MOTION_ART}<div class="art">${sl.art}</div>`);
  const slideHtml = (sl, i) => `<a class="slide${i === 0 ? " on" : ""}" href="${sl.href}" style="--c1:${sl.p[0]};--c2:${sl.p[1]}">${slideMedia(sl)}${MOTION}${sl.live ? `<span class="lbl"><i></i>${H(tt.live)}</span>` : ""}${sl.eyebrow ? `<span class="eyebrow">${H(sl.eyebrow)}</span>` : ""}<h2>${H(sl.title)}</h2>${sl.sub ? `<p>${H(sl.sub)}</p>` : ""}<span class="go">${H(sl.cta)}</span></a>`;
  const palOf = (key) => { let h = 0; for (let i = 0; i < key.length; i++) h = (h * 31 + key.charCodeAt(i)) >>> 0; return ["#3A2A17,#0F0A05","#122B45,#070D15","#2A2A30,#0A0A0D","#3A1F2C,#120810","#1C3328,#06100B","#2E2140,#0C0814","#22303A,#070B0E"][h % 7].split(","); };
  const linkOf = (l) => { l = l || ""; if (l.startsWith("cat:") && CATPAGES[l.slice(4)]) return `${t.site}${P}/c/${CATPAGES[l.slice(4)]}/`; if (l.startsWith("cat:")) return `${t.site}${P}/?c=${l.slice(4)}`; if (l.startsWith("seller:")) return `${t.site}${P}/${l.slice(7)}/profile/`; if (l.startsWith("show:")) { const s = DATA.shows.find((x) => x.id === l.slice(5)); const j = s && jById[s.jeweler_id]; return j ? `${t.site}${P}/${j.slug}/${s.slug}/` : `${t.site}${P}/`; } return l || `${t.site}${P}/`; };
  const slidesHl = [], slidesSh = [];
  // 9/11 (Elena): sotto le slide degli eventi (HOME.sub ancora valido) niente «Gemmologa in diretta su richiesta»
  const romeToday = new Intl.DateTimeFormat("en-CA", { timeZone: "Europe/Rome", year: "numeric", month: "2-digit", day: "2-digit" }).format(new Date());
  const evLive = (k) => { const s = (HOME.sub || {})[k]; return !!s && (!s.until || romeToday <= s.until); };
  for (const h of (DATA.highlights || [])) if (Object.hasOwn(HOME.slides, "h" + h.id)) slidesHl.push({ key: "h" + h.id, p: palOf("h" + h.id), img: hlFile[h.id] ? `${t.site}${P}/img/${hlFile[h.id]}` : (/^https?:/.test(h.image || "") ? h.image : ""), video: h.video_url || "", art: (h.link || "").startsWith("cat:") ? catArt(h.link.slice(4)) : ART.sparkle, eyebrow: "", title: HOME.slides["h" + h.id], ev: evLive("h" + h.id), sub: "", cta: tt.discover, href: ((c) => CATPAGES[c] ? `${t.site}${P}/c/${CATPAGES[c]}/` : linkOf(h.link))(Object.keys(HOME.cats).find((k) => HOME.cats[k] === HOME.slides["h" + h.id]) || ""), live: false });
  for (const s of week) { if (!Object.hasOwn(HOME.slides, "s" + s.id)) continue; const j = jById[s.jeweler_id]; const isLive = s.status === "live"; const firstCat = (s.categories || [])[0]; const pc = (piecesByShow[s.id] || [])[0]; const img = coverSrc(t, P, s.id) || (pc && photoFile[pc.id] ? `${t.site}${P}/img/${photoFile[pc.id]}` : ""); slidesSh.push({ at0: new Date(s.scheduled_at).getTime(), p: palOf(j.slug), img, art: pc ? (ART[pc.art] || ART.ring) : catArt(firstCat), eyebrow: (firstCat && Object.hasOwn(HOME.cats, firstCat) && HOME.cats[firstCat] !== HOME.slides["s" + s.id] ? HOME.cats[firstCat] + " · " : "") + j.name, title: HOME.slides["s" + s.id], sub: "", cta: isLive ? tt.enter : tt.discover, href: isLive ? `${t.site}${P}/${j.slug}/?s=${s.id}` : `${t.site}${P}/${j.slug}/${s.slug}/`, live: isLive }); }
  // 12/11 (Elena): ordine cronologico, come in vetrina.html: dirette in onda, poi le slide con una data dalla più vicina
  // (serate degli eventi a mezzanotte ora italiana, dirette all'orario d'inizio), poi quelle senza data nell'ordine di sempre
  const romeTime = (ymdhm) => { const q = String(ymdhm).split("T"), p = q[0].split("-"), hm = (q[1] || "00:00").split(":"), g = Date.UTC(+p[0], +p[1] - 1, +p[2], +hm[0], +hm[1]); const o = {}; new Intl.DateTimeFormat("en-US", { timeZone: "Europe/Rome", hourCycle: "h23", year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit" }).formatToParts(new Date(g)).forEach((x) => { o[x.type] = x.value; }); return g - (Date.UTC(+o.year, +o.month - 1, +o.day, +o.hour % 24, +o.minute) - g); };
  for (const sl of slidesHl) { const s = (HOME.sub || {})[sl.key]; sl.at = sl.ev && s && s.until ? romeTime(s.start || s.until) : 0; }
  for (const sl of slidesSh) sl.at = sl.live ? 0 : sl.at0;
  const slides = [...slidesSh.filter((x) => x.live), ...[...slidesSh.filter((x) => !x.live), ...slidesHl.filter((x) => x.at)].sort((a, b) => a.at - b.at), ...slidesHl.filter((x) => !x.at)];
  const hero = slides.slice(0, 12).map(slideHtml).join("");
  // messaggi sotto il carosello della prima slide e box «Vendi in diretta», come li scrive la pagina: senza JS, per Google e le anteprime dei link
  const slugOf = (title) => { title = title || ""; return Object.keys(HOME.cats).find((k) => HOME.cats[k] === title || (/^Specials/.test(title) && /^Specials/.test(HOME.cats[k]))) || ""; };
  const tCat = slides[0] ? slugOf(slides[0].title) : "";
  const tCatItems = (tt.trustCats || {})[tCat], trustItems = (tCatItems || [tt.trust[0], tt.trust[1]]).concat(tCatItems || (slides[0] && slides[0].ev) ? [] : [tt.trust[2]]);   // 9/11 (Elena): gemmologa solo nel messaggio generico
  const trust = trustItems.map((x) => `<span><i></i>${H(x)}</span>`).join("");
  const cta = `<div><b>${H(tt.ctaTitle)}</b><small>${H(tt.ctaText)}</small><small class="coffer">${H(tt.ctaOfferH)}</small><ul class="clist">${tt.ctaOffer.map((x) => `<li>${H(x)}</li>`).join("")}</ul></div><a class="go" id="joinLink" href="${t.site}${P}/join/?lang=${lang}">${H(tt.ctaBtn)}</a>`;
  const dots = slides.slice(0, 12).map((_, i) => `<button type="button" class="${i === 0 ? "on" : ""}" aria-label="${i + 1}"></button>`).join("");
  const agenda = week.length ? `<div class="agenda">${week.map((s) => { const j = jById[s.jeweler_id]; const p = palOf(j.slug); const pc = (piecesByShow[s.id] || [])[0]; const img = coverSrc(t, P, s.id) || (pc && photoFile[pc.id] ? `${t.site}${P}/img/${photoFile[pc.id]}` : ""); const d = new Date(s.scheduled_at); const wd = new Intl.DateTimeFormat(LOC[lang], { weekday: "short", timeZone: "Europe/Rome" }).format(d), dn = new Intl.DateTimeFormat(LOC[lang], { day: "numeric", timeZone: "Europe/Rome" }).format(d), tm = new Intl.DateTimeFormat(LOC[lang], { hour: "2-digit", minute: "2-digit", hour12: false, timeZone: "Europe/Rome" }).format(d); const bits = [(s.lang || "").toUpperCase(), ...(s.categories || []).filter((c) => Object.hasOwn(HOME.cats, c)).slice(0, 2).map((c) => HOME.cats[c]), s.price_range].filter(Boolean).join(" · "); return `<a class="ag${s.status === "live" ? " live" : ""}" href="${s.status === "live" ? `${t.site}${P}/${j.slug}/?s=${s.id}` : `${t.site}${P}/${j.slug}/${s.slug}/`}"><div class="agd"><small>${H(s.status === "live" ? tt.live : wd)}</small><b>${H(dn)}</b><span>${H(tm)}</span></div><div class="agi" style="--c1:${p[0]};--c2:${p[1]}">${img ? `<img alt="" src="${img}">` : (pc ? (ART[pc.art] || ART.ring) : ART.ring)}</div><div class="agt"><small>${H(bits)}</small><b>${H(s.title)}</b><span>${H(j.name)}${j.city ? " · " + H(j.city) : ""}</span></div></a>`; }).join("")}</div>` : `<div class="empty">${H(tt.noWeek)}</div>`;
  const soon = rows.filter((s) => s.status !== "live" && new Date(s.scheduled_at).getTime() > Date.now() + 7 * 86400000).sort((a, b) => new Date(a.scheduled_at) - new Date(b.scheduled_at)).map(card).join("");
  const tiles = DATA.categories.filter((c) => Object.hasOwn(HOME.cats, c.slug)).map((c) => `<a class="tile ph" href="${t.site}${P}/?c=${c.slug}"><img class="ti" alt="" src="${t.site}${P}/img/tiles/${c.slug}.jpg">${ART[c.art] || ART.ring}<b>${H(HOME.cats[c.slug])}</b></a>`).join("");
  const shops = PUB.map((j) => `<a class="seller" href="${t.site}${P}/${j.slug}/profile/"><span class="big">${H(j.name.charAt(0).toUpperCase())}</span><b>${H(j.name)}</b><small>${H(j.city || "")}<br>${H(j.kind === "gems" ? tt.gems : tt.shop)}</small></a>`).join("");
  html = html.replace(/<(\w+)([^>]*) data-t="(\w+)"([^>]*)><\/\1>/g, (m, tag, a, key, b) => `<${tag}${a} data-t="${key}"${b}>${H(tt[key] || "")}</${tag}>`).replace('<small id="tag"></small>', `<small id="tag"><span class="tl1">${H(tt.tagLine || tt.tag)}</span><span class="tl2">${H((tt.tagSocial || [])[0] || "")}<b class="tlive">${H((tt.tagSocial || [])[1] || "")}</b>${H((tt.tagSocial || [])[2] || "")}</span></small>`);
  return html.replace('<div class="track" id="track"></div>', `<div class="track" id="track">${hero}</div>`).replace('<div class="dots" id="dots"></div>', `<div class="dots" id="dots">${dots}</div>`).replace('<div id="weekBody"></div>', `<div id="weekBody">${agenda}</div>`)
    .replace('<div class="grid" id="gridLive"></div>', `<div class="grid" id="gridLive">${live}</div>`)
    .replace('<div class="grid" id="gridSoon"></div>', `<div class="grid" id="gridSoon">${soon}</div>`)
    .replace('<div class="tiles" id="tiles"></div>', `<div class="tiles" id="tiles">${tiles}</div>`)
    .replace('<div class="shops" id="shopsRow"></div>', `<div class="shops" id="shopsRow">${shops}</div>`)
    .replace('<div class="trust" id="trust"></div>', `<div class="trust" id="trust">${trust}</div>`)
    .replace('<div class="cta" id="cta"></div>', `<div class="cta" id="cta">${cta}</div>`)
    .replace('<section id="live">', live ? '<section id="live">' : '<section id="live" hidden>');
}

for (const t of TARGETS) {
  const P = t.prefix;
  const write = (rel, body) => { const p = path.join(t.out, rel); fs.mkdirSync(path.dirname(p), { recursive: true }); fs.writeFileSync(p, body); };
  write("manifest.webmanifest", JSON.stringify({
    name: "Uniqaia · Fine jewelry & gemstones live",
    short_name: "Uniqaia",
    description: "Dirette di gioiellerie e Commercianti di Pietre Preziose selezionati. Gemmologa in diretta su richiesta.",
    start_url: P + "/?src=app",
    scope: P + "/",
    display: "standalone",
    orientation: "portrait",
    lang: "en",
    background_color: "#FFFFFF",
    theme_color: "#15121C",
    categories: ["shopping", "lifestyle"],
    icons: [
      { src: P + "/img/uniqaia-icon-192.png", sizes: "192x192", type: "image/png" },
      { src: P + "/img/uniqaia-icon-512.png", sizes: "512x512", type: "image/png" },
      { src: P + "/img/uniqaia-icon-maskable.png", sizes: "512x512", type: "image/png", purpose: "maskable" }
    ]
  }, null, 1));
  // Service worker: le pagine arrivano sempre dalla rete (così le correzioni si vedono subito),
  // le immagini dalla cache e si aggiornano in sottofondo, e senza rete si vede l'ultima versione vista.
  write("sw.js", `var V = "uniqaia-${IMGV}", START = ${JSON.stringify(P + "/?src=app")};
self.addEventListener("install", function(){ self.skipWaiting(); });
self.addEventListener("activate", function(e){ e.waitUntil(caches.keys().then(function(ks){ return Promise.all(ks.map(function(k){ return k === V ? null : caches.delete(k); })); }).then(function(){ return self.clients.claim(); })); });
self.addEventListener("fetch", function(e){
  var req = e.request; if (req.method !== "GET") return;
  var url; try { url = new URL(req.url); } catch (err) { return; }
  if (url.origin !== location.origin) return;
  if (/\\.(?:jpg|jpeg|png|svg|webp|woff2?)$/i.test(url.pathname)) {
    e.respondWith(caches.open(V).then(function(c){
      return c.match(req).then(function(hit){
        var net = fetch(req).then(function(res){ if (res && res.ok) c.put(req, res.clone()); return res; }).catch(function(){ return hit; });
        return hit || net;
      });
    }));
    return;
  }
  if (req.mode === "navigate" || url.pathname.endsWith("/") || /\\.html?$/.test(url.pathname)) {
    e.respondWith(fetch(req).then(function(res){
      if (res && res.ok) { var cp = res.clone(); caches.open(V).then(function(c){ c.put(req, cp); }); }
      return res;
    }).catch(function(){ return caches.match(req).then(function(hit){ return hit || caches.match(START); }); }));
  }
});
`);
  const vet = render(t, "vetrina", {});
  if (!vet.includes(CATVAR)) throw new Error("vetrina: manca " + CATVAR);
  const vetFor = (cat) => vet.replace(CATVAR, `var CATPAGES = ${JSON.stringify(CATPAGES)}, PAGECAT = ${JSON.stringify(cat)};`).replace('var IMGV = "";', `var IMGV = ${JSON.stringify(IMGV)};`);
  const home = vimgHtml(prerenderVetrina(t, vetFor("")));
  write("index.html", SALON_ON ? beforeBodyEnd(home, salonHome(t)) : home);
  const joinDoc = render(t, "join", {});
  write("join/index.html", SALON_ON ? joinDoc.replace("var SALON = null,", () => "var SALON = " + JSON.stringify(salonPick(["brand", "hmLive", "jTwoT", "jTwoLiveL", "jTwoSalonL", "jTwoPrice", "jTwoOne", "hmSalonCta", "jChannels", "jChNote"])) + ",") : joinDoc);
  write("wheel-admin/index.html", render(t, "wheel-admin", { tokenParam: "k" }));
  write("admin/index.html", render(t, "seller-admin", { tokenParam: "k" }));
  write("pay/index.html", render(t, "pay", {}));
  // 15/11: pagina personale dello spettatore (My Saved Lives, promemoria, My Invitations); non indicizzata
  const LOGO = tpl("vetrina.html").match(/<a class="logo"[^>]*>([\s\S]*?)<\/a>/)[1];
  const meDoc = noindex(render(t, "me", {}).replace("<!--LOGO-->", LOGO));
  write("me/index.html", SALON_ON ? meDoc.replace("var SALON = null;", () => "var SALON = " + JSON.stringify(salonPick(["meT", "meLead", "meOpen", "meWaiting", "meClosed", "wishN"])) + ";") : meDoc);
  const viewer = render(t, "viewer", { tokenParam: "t" });
  const panel = render(t, "panel", { tokenParam: "k" }).replace("<!--SALON-->", SALON_ON ? '<section class="card" id="salonCard" hidden><p class="eyebrow">The Private Salon</p><p class="hint" style="text-align:start">Eventi privati a casa di una hostess, con il tuo campionario: catalogo privato, inviti, wishlist, vendite e dono della hostess. Uniqaia non incassa e non prende commissioni.</p><div class="actions"><a class="btn sm dark" id="salonLink" href="#">Apri il Private Salon →</a></div></section>' : "");
  // 28/11 · The Private Salon (solo con UQ_SALON=1): pagine non indicizzate
  const salonSeller = SALON_ON ? noindex(render(t, "salon-seller", { tokenParam: "k" })) : "";
  if (SALON_ON) {
    write("salon/index.html", noindex(render(t, "salon", {}).replace("<!--LOGO-->", LOGO)));
    write("private-salon/index.html", noindex(render(t, "salon-landing", {}).replace("<!--LOGO-->", LOGO)));
    write("_salon-seller.html", salonSeller);
  }
  const profile = render(t, "profile", {});
  write("_viewer.html", viewer);
  write("_panel.html", panel);
  write("_profile.html", profile);
  write("_landing.html", landingFallback(t));
  // Una cartella per ogni venditore noto (indirizzi "veri" con risposta 200); gli altri passano dal 404.html
  for (const s of sellers) { const d = DEMO_SELLERS.includes(s), f = (x) => d ? noindex(x) : x; write(`${s}/index.html`, f(viewer)); write(`${s}/panel/index.html`, f(panel)); write(`${s}/profile/index.html`, f(profile)); if (SALON_ON) write(`${s}/salon/index.html`, salonSeller); }
  // Una pagina per ogni diretta pubblica
  const urls = [`${t.site}${P}/`, `${t.site}${P}/join/`, ...sellers.filter((s) => !DEMO_SELLERS.includes(s)).map((s) => `${t.site}${P}/${s}/profile/`)];
  for (const [cat, page] of Object.entries(CATPAGES)) { write(`c/${page}/index.html`, vimgHtml(catPageDoc(t, vetFor(cat), cat, page))); urls.push(`${t.site}${P}/c/${page}/`); }
  let nLanding = 0;
  for (const s of DATA.shows) {
    const j = jById[s.jeweler_id]; if (!j || !s.slug) continue;
    for (const lang of LANGS) {
      const demo = DEMO_SELLERS.includes(j.slug); let doc = landingFor(t, s, lang); if (!doc) continue; if (demo) doc = noindex(doc);
      write(lang === DEF ? `${j.slug}/${s.slug}/index.html` : `${j.slug}/${s.slug}/${lang}/index.html`, doc);
      if (lang === DEF) write(`${j.slug}/${s.slug}/${DEF}/index.html`, doc);   // 15/11: il vecchio indirizzo /en/ resta valido (canonical alla radice)
      if (!demo) urls.push(lang === DEF ? `${t.site}${P}/${j.slug}/${s.slug}/` : `${t.site}${P}/${j.slug}/${s.slug}/${lang}/`);
      if (lang === DEF) nLanding++;
    }
  }
  write("sitemap.xml", `<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n${urls.map((u) => `  <url><loc>${H(u)}</loc></url>`).join("\n")}\n</urlset>\n`);
  const RB = SALON_ON ? "Disallow: /salon/\nDisallow: /*/salon/\nDisallow: /private-salon/\n" : "";
  if (P === "") write("robots.txt", RB ? (DEMO ? `User-agent: *\nAllow: /\nDisallow: /*/panel/\nDisallow: /wheel-admin/\nDisallow: /admin/\nDisallow: /pay/\nDisallow: /me/\nDisallow: /social/\n${RB}` : `User-agent: *\nAllow: /\nDisallow: /*/panel/\nDisallow: /wheel-admin/\nDisallow: /admin/\nDisallow: /pay/\nDisallow: /me/\nDisallow: /social/\n${RB}Sitemap: ${t.site}/sitemap.xml\n`) : DEMO ? `User-agent: *\nAllow: /\nDisallow: /*/panel/\nDisallow: /wheel-admin/\nDisallow: /admin/\nDisallow: /pay/\nDisallow: /me/\nDisallow: /social/\n` : `User-agent: *\nAllow: /\nDisallow: /*/panel/\nDisallow: /wheel-admin/\nDisallow: /admin/\nDisallow: /pay/\nDisallow: /me/\nDisallow: /social/\nSitemap: ${t.site}/sitemap.xml\n`);
  // Immagini (logo, icona, anteprima, copertine, foto) condivise tra le due versioni
  if (P === "") { fs.cpSync(IMG, path.join(t.out, "img"), { recursive: true }); }
  // 404.html: instrada <prefix>/<slug>, /panel, /profile e <prefix>/<slug>/<diretta> verso le pagine giuste
  const notFound = `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Pagina non trovata</title>
<style>body{margin:0;font-family:system-ui,sans-serif;background:#FBF8F2;color:#2B2520;display:grid;place-items:center;min-height:100vh}p{text-align:center;padding:24px;line-height:1.6}a{color:inherit}</style></head>
<body><script>
(function(){
  var m = location.pathname.match(/^${esc(P)}\\/([a-z0-9-]{2,40})(?:\\/([a-z0-9-]{2,60}))?\\/?$/);
  if (!m || m[1] === "join" || m[1] === "img" || m[1] === "pay" || m[1] === "admin" || m[1] === "wheel-admin" || m[1] === "me"${SALON_ON ? ' || m[1] === "salon" || m[1] === "private-salon"' : ""}) return;
  var f = !m[2] ? "${P}/_viewer.html" : (m[2] === "panel" ? "${P}/_panel.html" : (m[2] === "profile" ? "${P}/_profile.html" : ${SALON_ON ? `(m[2] === "salon" ? "${P}/_salon-seller.html" : "${P}/_landing.html")` : `"${P}/_landing.html"`}));
  fetch(f, { cache: "no-store" }).then(function(r){ return r.text(); }).then(function(h){ document.open(); document.write(h); document.close(); });
})();
</script><p><b>Pagina non trovata · Page not found</b><br><a href="${P}/">Vai alla vetrina · Go to the showcase</a></p></body></html>
`;
  fs.writeFileSync(t.notFound, notFound);
  console.log(`${path.relative(ROOT, t.out) || "."}: vetrina, join, ${sellers.length} venditori, ${nLanding} pagine di diretta, sitemap`);
}
