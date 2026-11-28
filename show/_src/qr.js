// 28/11/2026 · QR code per il Private Salon (inviti e schede dei gioielli), senza librerie esterne.
// Modalità byte, correzione M, versioni 1–10 (fino a 213 byte). Algoritmo dello standard ISO/IEC 18004, scritto sulla traccia
// del generatore di Nayuki (licenza MIT). Uso: UQQR.svg(testo, {px, margin, dark, light}) → stringa SVG; UQQR.draw(ctx, testo, x, y, lato).
(function(){
  // [codeword totali, codeword di correzione per blocco, blocchi] per la correzione M
  var M = [null, [26,10,1], [44,16,1], [70,26,1], [100,18,2], [134,24,2], [172,16,4], [196,18,4], [242,22,4], [292,22,5], [346,26,5]];
  var ALIGN = [null, [], [6,18], [6,22], [6,26], [6,30], [6,34], [6,22,38], [6,24,42], [6,26,46], [6,28,50]];
  function mul(x, y){ var z = 0; for (var i = 7; i >= 0; i--) { z = (z << 1) ^ ((z >>> 7) * 0x11D); z ^= ((y >>> i) & 1) * x; } return z & 255; }
  function divisor(deg){ var r = []; for (var i = 0; i < deg - 1; i++) r.push(0); r.push(1); var root = 1;
    for (i = 0; i < deg; i++) { for (var j = 0; j < r.length; j++) { r[j] = mul(r[j], root); if (j + 1 < r.length) r[j] ^= r[j + 1]; } root = mul(root, 2); } return r; }
  function remainder(data, div){ var r = div.map(function(){ return 0; });
    data.forEach(function(b){ var f = b ^ r.shift(); r.push(0); div.forEach(function(c, i){ r[i] ^= mul(c, f); }); }); return r; }
  function utf8(s){ var out = []; s = unescape(encodeURIComponent(s)); for (var i = 0; i < s.length; i++) out.push(s.charCodeAt(i)); return out; }

  function matrix(text){
    var bytes = utf8(text), ver = 0;
    for (var v = 1; v <= 10; v++) { var t = M[v], cap = (t[0] - t[1] * t[2]) * 8; if (4 + (v < 10 ? 8 : 16) + bytes.length * 8 <= cap) { ver = v; break; } }
    if (!ver) throw new Error("QR: testo troppo lungo");
    var spec = M[ver], nData = spec[0] - spec[1] * spec[2], bits = [];
    function put(val, n){ for (var i = n - 1; i >= 0; i--) bits.push((val >>> i) & 1); }
    put(4, 4); put(bytes.length, ver < 10 ? 8 : 16); bytes.forEach(function(b){ put(b, 8); });
    put(0, Math.min(4, nData * 8 - bits.length)); while (bits.length % 8) bits.push(0);
    var data = []; for (var i = 0; i < bits.length; i += 8) data.push(parseInt(bits.slice(i, i + 8).join(""), 2));
    for (var pad = 0xEC; data.length < nData; pad ^= 0xEC ^ 0x11) data.push(pad);
    // blocchi: i primi corti, gli ultimi di un codeword in più
    var nb = spec[2], short = Math.floor(spec[0] / nb), nShort = nb - spec[0] % nb, div = divisor(spec[1]), blocks = [], eccs = [], k = 0;
    for (i = 0; i < nb; i++) { var len = short - spec[1] + (i < nShort ? 0 : 1), blk = data.slice(k, k + len); k += len; blocks.push(blk); eccs.push(remainder(blk, div)); }
    var all = [], maxLen = short - spec[1] + 1;
    for (i = 0; i < maxLen; i++) blocks.forEach(function(b){ if (i < b.length) all.push(b[i]); });
    for (i = 0; i < spec[1]; i++) eccs.forEach(function(e){ all.push(e[i]); });

    var size = ver * 4 + 17, mod = [], fn = [];
    for (i = 0; i < size; i++) { mod.push(new Array(size).fill(false)); fn.push(new Array(size).fill(false)); }
    function setF(x, y, d){ mod[y][x] = d; fn[y][x] = true; }
    for (i = 0; i < size; i++) { setF(6, i, i % 2 === 0); setF(i, 6, i % 2 === 0); }
    [[3,3],[size-4,3],[3,size-4]].forEach(function(c){
      for (var dy = -4; dy <= 4; dy++) for (var dx = -4; dx <= 4; dx++) { var d = Math.max(Math.abs(dx), Math.abs(dy)), x = c[0] + dx, y = c[1] + dy;
        if (x >= 0 && x < size && y >= 0 && y < size) setF(x, y, d !== 2 && d !== 4); } });
    var al = ALIGN[ver], na = al.length;
    for (i = 0; i < na; i++) for (var j = 0; j < na; j++) { if ((i === 0 && j === 0) || (i === 0 && j === na - 1) || (i === na - 1 && j === 0)) continue;
      for (dy = -2; dy <= 2; dy++) for (dx = -2; dx <= 2; dx++) setF(al[i] + dx, al[j] + dy, Math.max(Math.abs(dx), Math.abs(dy)) !== 1); }
    function format(mask){
      var d = (0 << 3) | mask, r = d;   // correzione M = 00
      for (var i = 0; i < 10; i++) r = (r << 1) ^ ((r >>> 9) * 0x537);
      var b = ((d << 10) | r) ^ 0x5412, g = function(n){ return ((b >>> n) & 1) !== 0; };
      for (i = 0; i <= 5; i++) setF(8, i, g(i));
      setF(8, 7, g(6)); setF(8, 8, g(7)); setF(7, 8, g(8));
      for (i = 9; i < 15; i++) setF(14 - i, 8, g(i));
      for (i = 0; i < 8; i++) setF(size - 1 - i, 8, g(i));
      for (i = 8; i < 15; i++) setF(8, size - 15 + i, g(i));
      setF(8, size - 8, true);
    }
    format(0);
    if (ver >= 7) { var r = ver; for (i = 0; i < 12; i++) r = (r << 1) ^ ((r >>> 11) * 0x1F25); var vb = (ver << 12) | r;
      for (i = 0; i < 18; i++) { var bit = ((vb >>> i) & 1) !== 0, a = size - 11 + i % 3, bb = Math.floor(i / 3); setF(a, bb, bit); setF(bb, a, bit); } }
    // dati a zig-zag
    var n = 0;
    for (var right = size - 1; right >= 1; right -= 2) {
      if (right === 6) right = 5;
      for (var vert = 0; vert < size; vert++) for (j = 0; j < 2; j++) {
        var x = right - j, up = ((right + 1) & 2) === 0, y = up ? size - 1 - vert : vert;
        if (!fn[y][x] && n < all.length * 8) { mod[y][x] = ((all[n >>> 3] >>> (7 - (n & 7))) & 1) !== 0; n++; }
      }
    }
    var masks = [function(x,y){ return (x + y) % 2 === 0; }, function(x,y){ return y % 2 === 0; }, function(x){ return x % 3 === 0; }, function(x,y){ return (x + y) % 3 === 0; },
      function(x,y){ return (Math.floor(x / 3) + Math.floor(y / 2)) % 2 === 0; }, function(x,y){ return x * y % 2 + x * y % 3 === 0; },
      function(x,y){ return (x * y % 2 + x * y % 3) % 2 === 0; }, function(x,y){ return ((x + y) % 2 + x * y % 3) % 2 === 0; }];
    function apply(m){ for (var y = 0; y < size; y++) for (var x = 0; x < size; x++) if (!fn[y][x] && masks[m](x, y)) mod[y][x] = !mod[y][x]; }
    function penalty(){
      var p = 0, dark = 0, x, y, run, c;
      for (y = 0; y < size; y++) { run = 1; for (x = 1; x <= size; x++) { if (x < size && mod[y][x] === mod[y][x-1]) run++; else { if (run >= 5) p += run - 2; run = 1; } } }
      for (x = 0; x < size; x++) { run = 1; for (y = 1; y <= size; y++) { if (y < size && mod[y][x] === mod[y-1][x]) run++; else { if (run >= 5) p += run - 2; run = 1; } } }
      for (y = 0; y < size - 1; y++) for (x = 0; x < size - 1; x++) { c = mod[y][x]; if (c === mod[y][x+1] && c === mod[y+1][x] && c === mod[y+1][x+1]) p += 3; }
      for (y = 0; y < size; y++) for (x = 0; x < size; x++) if (mod[y][x]) dark++;
      return p + Math.floor(Math.abs(dark * 20 - size * size * 10) / (size * size)) * 10;
    }
    var best = 0, bestP = Infinity;
    for (var m = 0; m < 8; m++) { apply(m); format(m); var pp = penalty(); if (pp < bestP) { bestP = pp; best = m; } apply(m); }
    apply(best); format(best);
    return { size: size, mod: mod };
  }
  function svg(text, o){
    o = o || {}; var q = matrix(text), mg = o.margin == null ? 4 : o.margin, n = q.size + mg * 2, d = "";
    for (var y = 0; y < q.size; y++) for (var x = 0; x < q.size; x++) if (q.mod[y][x]) d += "M" + (x + mg) + "," + (y + mg) + "h1v1h-1z";
    return '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ' + n + ' ' + n + '"' + (o.px ? ' width="' + o.px + '" height="' + o.px + '"' : '') + ' shape-rendering="crispEdges" role="img" aria-label="QR">'
      + '<rect width="100%" height="100%" fill="' + (o.light || "#fff") + '"/><path fill="' + (o.dark || "#16181D") + '" d="' + d + '"/></svg>';
  }
  function draw(ctx, text, x0, y0, side, o){
    o = o || {}; var q = matrix(text), mg = o.margin == null ? 4 : o.margin, n = q.size + mg * 2, s = side / n;
    ctx.fillStyle = o.light || "#fff"; ctx.fillRect(x0, y0, side, side); ctx.fillStyle = o.dark || "#16181D";
    for (var y = 0; y < q.size; y++) for (var x = 0; x < q.size; x++) if (q.mod[y][x]) ctx.fillRect(Math.floor(x0 + (x + mg) * s), Math.floor(y0 + (y + mg) * s), Math.ceil(s), Math.ceil(s));
  }
  var api = { matrix: matrix, svg: svg, draw: draw };
  if (typeof module !== "undefined") module.exports = api; else window.UQQR = api;
})();
