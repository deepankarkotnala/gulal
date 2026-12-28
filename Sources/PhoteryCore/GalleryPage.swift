import CoreGraphics
import Foundation

/// The web page of a gallery. One file without anything from elsewhere: no fonts, no scripts, no counting of visitors.
extension Gallery {
    private struct Words {
        let photos, how, plain, only, all, send, done, note, whatsapp, mail, copy, copied, file, close, next, previous, love, number, lost, live, empty: String
        static let english = Words(photos: "photos", how: "Tap the heart on every photo you love. When you are done, press Send.", plain: "Write down the numbers of the photos you love and send them to your photographer.", only: "Show only your favourites", all: "Show all", send: "Send", done: "Done",
                                   note: "Anything your photographer should know?", whatsapp: "Send by WhatsApp", mail: "Send by email", copy: "Copy the message", copied: "Copied. Paste it into a message to your photographer.", file: "Save as a file", close: "Close", next: "Next photo", previous: "Previous photo", love: "Favourite", number: "Photo",
                                   lost: "No connection to the photographer's Mac. Your hearts are kept on this phone.", live: "Your photographer already sees your hearts. You can still change them.", empty: "No hearts yet. Tap one on a photo you love.")
        static let hindi = Words(photos: "तस्वीरें", how: "जो तस्वीर पसंद आए, उस पर दिल दबाएँ। चुन लेने के बाद “भेजें” दबाएँ।", plain: "अपनी पसंद की तस्वीरों के नंबर लिखकर अपने फ़ोटोग्राफ़र को भेजें।", only: "सिर्फ़ पसंदीदा दिखाएँ", all: "सभी दिखाएँ", send: "भेजें", done: "हो गया",
                                 note: "फ़ोटोग्राफ़र से कुछ कहना है?", whatsapp: "WhatsApp से भेजें", mail: "ईमेल से भेजें", copy: "संदेश कॉपी करें", copied: "कॉपी हो गया। इसे अपने फ़ोटोग्राफ़र को भेजे जाने वाले संदेश में पेस्ट करें।", file: "फ़ाइल के रूप में सहेजें", close: "बंद करें", next: "अगली तस्वीर", previous: "पिछली तस्वीर", love: "पसंदीदा", number: "तस्वीर",
                                 lost: "फ़ोटोग्राफ़र के Mac से संपर्क नहीं है। आपकी पसंद इस फ़ोन पर सुरक्षित है।", live: "आपकी पसंद फ़ोटोग्राफ़र को दिख रही है। आप अब भी बदल सकते हैं।", empty: "अभी कोई दिल नहीं। जो तस्वीर पसंद आए, उस पर दबाएँ।")
    }
    /// Text for a page: names may contain anything.
    static func safe(_ s: String) -> String { s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;") }
    /// The same inside a script.
    private static func quoted(_ s: String) -> String { ((try? JSONEncoder().encode(s)).flatMap { String(data: $0, encoding: .utf8) } ?? "\"\"").replacingOccurrences(of: "<", with: "\\u003C").replacingOccurrences(of: "\u{2028}", with: "\\u2028") }

    /// `live`: served by Photery itself, which takes the hearts at once.
    public func page(live: Bool = false) -> String {
        let t = language == .hindi ? Words.hindi : Words.english, h = Gallery.safe, q = Gallery.quoted
        let heart = "<svg viewBox=\"0 0 24 24\" aria-hidden=\"true\"><path d=\"M12 20.6C5.4 15.7 2.6 12.3 2.6 8.7 2.6 6 4.7 4 7.2 4c1.9 0 3.7 1.1 4.8 2.9C13.1 5.1 14.9 4 16.8 4c2.5 0 4.6 2 4.6 4.7 0 3.6-2.8 7-9.4 11.9z\"/></svg>"
        let figures = items.enumerated().map { n, i -> String in
            let r = Double(max(i.width, 1)) / Double(max(i.height, 1)), f = Gallery.number(n + 1)
            return "<figure id=\"p\(n + 1)\" style=\"--r:\(String(format: "%.4f", r))\"><a href=\"photos/\(f)\"><img src=\"small/\(f)\" width=\"\(i.width)\" height=\"\(i.height)\" loading=\"\(n < 8 ? "eager" : "lazy")\" decoding=\"async\" alt=\"\(t.number) \(n + 1)\"></a><figcaption>\(n + 1)</figcaption><button class=\"love\" aria-pressed=\"false\" aria-label=\"\(t.love), \(t.number) \(n + 1)\">\(heart)</button></figure>"
        }.joined(separator: "\n")
        func names(_ stacked: Bool) -> String { let l = Gallery.lettering(title, font: font, stacked: stacked); return "<svg class=\"\(stacked ? "tall" : "long")\" viewBox=\"0 0 \(String(format: "%.0f %.0f", l.size.width, l.size.height))\" style=\"--w:\(String(format: "%.3f", l.size.width / max(l.size.height, 1)))\" aria-hidden=\"true\"><path d=\"\(l.d)\"/></svg>" }
        func file(_ c: Cover) -> String { "photos/" + Gallery.number(min(max(c.number, 1), items.count)) }
        func at(_ c: Cover) -> String { String(format: "%.0f%% %.0f%%", c.focus.x * 100, c.focus.y * 100) }
        let top = items.isEmpty ? "" : "<picture style=\"--p:\(at(cover));--w:\(at(wide))\"><source media=\"(min-aspect-ratio:1/1)\" srcset=\"\(file(wide))\"><img src=\"\(file(cover))\" alt=\"\"></picture>"
        let digits = phone.filter(\.isNumber)
        return Gallery.template
            .replacingOccurrences(of: "{{live}}", with: live ? "1" : "0").replacingOccurrences(of: "{{lang}}", with: language.rawValue)
            .replacingOccurrences(of: "{{script}}", with: Gallery.script.replacingOccurrences(of: "{{id}}", with: id).replacingOccurrences(of: "{{phone}}", with: digits)
                .replacingOccurrences(of: "{{words}}", with: "{" + [("how", t.how), ("only", t.only), ("all", t.all), ("send", t.send), ("done", t.done), ("copied", t.copied), ("love", t.love), ("lost", t.lost), ("live", t.live), ("empty", t.empty), ("photos", t.photos), ("title", title)].map { "\($0.0):\(q($0.1))" }.joined(separator: ",") + "}"))
            .replacingOccurrences(of: "{{cover}}", with: top).replacingOccurrences(of: "{{names}}", with: title.isEmpty ? "" : "<h1 aria-label=\"\(h(title))\">\(names(true))\(names(false))</h1>")
            .replacingOccurrences(of: "{{line}}", with: line.isEmpty ? "" : "<p>\(h(line))</p>").replacingOccurrences(of: "{{count}}", with: "\(items.count) \(t.photos)").replacingOccurrences(of: "{{plain}}", with: t.plain)
            .replacingOccurrences(of: "{{heart}}", with: heart).replacingOccurrences(of: "{{only}}", with: t.only).replacingOccurrences(of: "{{send}}", with: live ? t.done : t.send).replacingOccurrences(of: "{{note}}", with: t.note)
            .replacingOccurrences(of: "{{whatsapp}}", with: t.whatsapp).replacingOccurrences(of: "{{mail}}", with: t.mail).replacingOccurrences(of: "{{copy}}", with: t.copy).replacingOccurrences(of: "{{file}}", with: t.file)
            .replacingOccurrences(of: "{{close}}", with: t.close).replacingOccurrences(of: "{{next}}", with: t.next).replacingOccurrences(of: "{{previous}}", with: t.previous)
            .replacingOccurrences(of: "{{title}}", with: h(title.isEmpty ? t.photos : title)).replacingOccurrences(of: "{{figures}}", with: figures)
    }

    private static let template = #"""
    <!doctype html>
    <html lang="{{lang}}">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
    <meta name="robots" content="noindex,nofollow">
    <meta name="referrer" content="no-referrer">
    <meta name="photery-live" content="{{live}}">
    <title>{{title}}</title>
    <style>
    :root{color-scheme:light dark;--paper:#fff;--ink:#171514;--soft:#69635f;--line:#e4e0dd;--heart:#c4213c;--gap:4px;--h:300px}
    @media (prefers-color-scheme:dark){:root{--paper:#131211;--ink:#f1eeeb;--soft:#a8a19c;--line:#2e2b29;--heart:#ff5b72}}
    *{box-sizing:border-box;margin:0}
    [hidden]{display:none!important}
    body{background:var(--paper);color:var(--ink);font:16px/1.5 system-ui,-apple-system,"Segoe UI",Roboto,"Noto Sans","Noto Sans Devanagari",sans-serif;-webkit-text-size-adjust:100%;-webkit-tap-highlight-color:transparent}
    body.open{overflow:hidden}
    button,.act{font:inherit;color:inherit;background:none;border:0;cursor:pointer;touch-action:manipulation}
    :focus-visible{outline:3px solid var(--heart);outline-offset:2px;border-radius:4px}
    svg{display:block}

    .cover{position:relative;height:86vh;height:86svh;background:#1b1918;overflow:hidden}
    .cover img{width:100%;height:100%;object-fit:cover;object-position:var(--p);display:block}
    @media (min-aspect-ratio:1/1){.cover img{object-position:var(--w)}}
    .cover::after{content:"";position:absolute;inset:45% 0 0;background:linear-gradient(transparent,rgba(12,9,8,.66))}
    .words{position:absolute;z-index:1;left:0;right:0;bottom:0;padding:0 24px max(30px,env(safe-area-inset-bottom));color:#fff;text-align:center}
    h1 svg{fill:currentColor;margin:0 auto}
    h1 .tall{height:min(36svh,calc(78vw / var(--w)))}
    h1 .long{display:none}
    .words p{margin-top:18px;font-size:15px;letter-spacing:.02em}
    @media (min-aspect-ratio:1/1){h1 .tall{display:none}h1 .long{display:block;width:min(64vw,900px,calc(24svh * var(--w)))}.words{padding-bottom:44px}}

    nav{position:sticky;top:0;z-index:5;display:flex;align-items:center;gap:8px;padding:8px 12px 8px 16px;padding-top:max(8px,env(safe-area-inset-top));background:var(--paper);border-bottom:1px solid var(--line)}
    nav span{flex:1;font-size:15px;color:var(--soft);font-variant-numeric:tabular-nums}
    .pill{display:flex;align-items:center;gap:7px;min-height:44px;padding:0 14px;border-radius:22px;border:1px solid var(--line);font-variant-numeric:tabular-nums}
    .pill svg{width:20px;height:20px;fill:var(--heart)}
    .pill[aria-pressed=true]{background:var(--ink);color:var(--paper);border-color:var(--ink)}
    .go{background:var(--heart);border-color:var(--heart);color:#fff;font-weight:600}
    @media (prefers-color-scheme:dark){.go{color:#1c0a0d}}
    .how{padding:22px 16px 20px;max-width:38em;text-wrap:balance}

    main{display:flex;flex-wrap:wrap;gap:var(--gap);padding:0 0 60px}
    main::after{content:"";flex-grow:1000}
    @media (max-width:640px){:root{--h:58vw}}
    @media (min-width:641px){main{padding:0 var(--gap) 60px}}
    figure{position:relative;flex:var(--r) 1 calc(var(--r) * var(--h));background:var(--line)}
    figure a{display:block}
    figure img{display:block;width:100%;height:auto;aspect-ratio:var(--r)}
    figcaption{position:absolute;left:0;bottom:0;padding:4px 9px;font-size:13px;color:#fff;text-shadow:0 0 4px rgba(0,0,0,.9),0 1px 2px rgba(0,0,0,.8);pointer-events:none;font-variant-numeric:tabular-nums}
    .love{position:absolute;right:0;bottom:0;width:52px;height:52px;display:none;place-items:center}
    .js .love{display:grid}
    .love svg{width:28px;height:28px;fill:rgba(0,0,0,.22);stroke:#fff;stroke-width:1.7;filter:drop-shadow(0 1px 2px rgba(0,0,0,.55));transition:transform .16s}
    .love[aria-pressed=true] svg{fill:var(--heart);stroke:#fff}
    .love:active svg{transform:scale(.86)}
    .only figure:not(.on){display:none}
    .none{padding:30px 16px 60px;color:var(--soft)}

    #view{position:fixed;inset:0;z-index:20;background:#000;color:#fff}
    #track{display:flex;height:100%;overflow-x:auto;overflow-y:hidden;scroll-snap-type:x mandatory;scrollbar-width:none;overscroll-behavior:contain}
    #track::-webkit-scrollbar{display:none}
    .leaf{flex:0 0 100%;height:100%;scroll-snap-align:center;scroll-snap-stop:always;display:grid;place-items:center;touch-action:pan-x pinch-zoom}
    .leaf img{grid-area:1/1;max-width:100%;max-height:100%;width:100%;height:100%;object-fit:contain;-webkit-user-select:none;user-select:none;-webkit-touch-callout:none}
    .top,.low{position:absolute;left:0;right:0;display:flex;align-items:center;transition:opacity .2s}
    .top{top:0;justify-content:space-between;padding:max(6px,env(safe-area-inset-top)) 6px 24px 18px;background:linear-gradient(rgba(0,0,0,.5),transparent);font-variant-numeric:tabular-nums}
    .low{bottom:0;justify-content:center;padding:34px 0 max(16px,env(safe-area-inset-bottom));background:linear-gradient(transparent,rgba(0,0,0,.5))}
    .round{width:52px;height:52px;display:grid;place-items:center}
    .round svg{width:26px;height:26px;fill:none;stroke:#fff;stroke-width:1.8;stroke-linecap:round}
    .low .love{position:static;display:grid;width:72px;height:64px}
    .low .love svg{width:42px;height:42px}
    .turn{position:absolute;top:50%;margin-top:-40px;width:64px;height:80px;display:none;place-items:center}
    .turn svg{width:30px;height:30px;fill:none;stroke:#fff;stroke-width:1.6;stroke-linecap:round;filter:drop-shadow(0 0 3px #000)}
    @media (hover:hover) and (pointer:fine){.turn{display:grid}}
    .turn.p{left:0}.turn.n{right:0}
    .calm .top,.calm .low,.calm .turn{opacity:0;pointer-events:none}
    .burst{position:absolute;left:50%;top:50%;width:130px;height:130px;margin:-65px;pointer-events:none;opacity:0}
    .burst svg{fill:var(--heart);width:100%;height:100%}
    .burst.go1{animation:burst .7s ease-out}
    @keyframes burst{0%{opacity:0;transform:scale(.4)}25%{opacity:.95;transform:scale(1.08)}60%{opacity:.95;transform:scale(1)}100%{opacity:0;transform:scale(1)}}

    dialog{margin:auto auto 0;width:100%;max-width:480px;max-height:92svh;border:0;border-radius:16px 16px 0 0;padding:22px 20px max(22px,env(safe-area-inset-bottom));background:var(--paper);color:var(--ink);overflow:auto}
    dialog::backdrop{background:rgba(0,0,0,.55)}
    @media (min-width:641px){dialog{margin:auto;border-radius:12px}}
    dialog h2{display:flex;align-items:center;gap:9px;font-size:21px;font-weight:600;line-height:1.3;margin-bottom:14px}
    dialog h2 svg{width:25px;height:25px;fill:var(--heart)}
    dialog label{display:block;color:var(--soft);font-size:15px;margin-bottom:6px}
    textarea{width:100%;min-height:76px;padding:10px 12px;border:1px solid var(--line);border-radius:8px;background:transparent;color:inherit;font:inherit;resize:vertical}
    .act{display:flex;align-items:center;justify-content:center;width:100%;min-height:48px;margin-top:10px;border:1px solid var(--line);border-radius:10px;text-decoration:none}
    .act.go{border-color:var(--heart);color:#fff}
    @media (prefers-color-scheme:dark){.act.go{color:#1c0a0d}}
    #said{min-height:1.5em;margin-top:12px;color:var(--soft);font-size:15px}
    #lost{position:fixed;z-index:30;left:12px;right:12px;bottom:max(12px,env(safe-area-inset-bottom));max-width:460px;margin:auto;padding:12px 16px;border-radius:10px;background:var(--ink);color:var(--paper);font-size:15px}
    @media (prefers-reduced-motion:reduce){*{animation:none!important;transition:none!important;scroll-behavior:auto!important}}
    @media print{nav,.love,.how{display:none!important}.cover{height:50vh}}
    </style>
    </head>
    <body>
    <header class="cover">{{cover}}<div class="words">{{names}}{{line}}</div></header>
    <nav hidden><span>{{count}}</span><button class="pill" id="only" aria-pressed="false" aria-label="{{only}}">{{heart}}<b id="n">0</b></button><button class="pill go" id="send" hidden>{{send}}</button></nav>
    <p class="how" id="how">{{plain}}</p>
    <main id="grid">
    {{figures}}
    </main>
    <p class="none" id="none" hidden></p>
    <div id="view" hidden role="dialog" aria-modal="true" aria-label="{{title}}">
    <div id="track"></div>
    <div class="top"><span id="at"></span><button class="round" id="shut" aria-label="{{close}}"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="M5 5l14 14M19 5L5 19"/></svg></button></div>
    <button class="turn p" id="prev" aria-label="{{previous}}"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="M15 4l-8 8 8 8"/></svg></button>
    <button class="turn n" id="next" aria-label="{{next}}"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="M9 4l8 8-8 8"/></svg></button>
    <div class="low"><button class="love" id="heart" aria-pressed="false">{{heart}}</button></div>
    <div class="burst" id="burst">{{heart}}</div>
    </div>
    <dialog id="sheet"><h2>{{heart}}<span id="sum"></span></h2>
    <div id="ways"><label for="note">{{note}}</label><textarea id="note" maxlength="600"></textarea>
    <a class="act go" id="wa" target="_blank" rel="noopener">{{whatsapp}}</a><a class="act" id="mail">{{mail}}</a><button class="act" id="copy">{{copy}}</button><button class="act" id="file">{{file}}</button></div>
    <p id="said" role="status"></p><button class="act" id="bye">{{close}}</button></dialog>
    <p id="lost" role="status" hidden></p>
    <script>
    {{script}}
    </script>
    </body>
    </html>
    """#

    private static let script = #"""
    (()=>{
    'use strict';
    const id='{{id}}',phone='{{phone}}',say={{words}};
    const $=s=>document.getElementById(s),live=document.querySelector('meta[name=photery-live]').content==='1';
    const figs=[...document.querySelectorAll('figure')],key='photery-'+id;
    document.documentElement.classList.add('js');
    document.querySelector('nav').hidden=false;
    $('how').textContent=say.how;
    const get=(k,d)=>{try{return JSON.parse(localStorage.getItem(k))??d}catch{return d}},put=(k,v)=>{try{localStorage.setItem(k,JSON.stringify(v))}catch{}};
    const mine=new Set(get(key,[]).filter(n=>n>=1&&n<=figs.length));
    let who=get('photery-who','');if(!who){who=Math.random().toString(36).slice(2,10);put('photery-who',who)}
    const list=()=>[...mine].sort((a,b)=>a-b);
    const short=l=>{const o=[];let a=null,b=0;const end=()=>{if(a!==null)o.push(a===b?a:a+1===b?a+', '+b:a+'-'+b)};for(const n of l){if(a!==null&&n===b+1)b=n;else{end();a=b=n}}end();return o.join(', ')};

    // While Photery itself shows the page, it gets every heart at once.
    let timer,tries=0;
    const post=()=>{clearTimeout(timer);timer=setTimeout(()=>fetch('favourites',{method:'POST',body:JSON.stringify({who,photos:list()})}).then(r=>{if(!r.ok)throw 0;tries=0;$('lost').hidden=true}).catch(()=>{$('lost').textContent=say.lost;$('lost').hidden=false;if(tries++<20)timer=setTimeout(post,3000)}),200)};

    const paint=n=>{const f=figs[n-1],on=mine.has(n);f.classList.toggle('on',on);f.querySelector('.love').setAttribute('aria-pressed',on)};
    const count=()=>{$('n').textContent=mine.size;$('send').hidden=!mine.size;const only=document.body.classList.contains('only');$('none').hidden=!only||mine.size>0;$('none').textContent=say.empty};
    const turn=(n,on)=>{on?mine.add(n):mine.delete(n);put(key,list());paint(n);count();if(n===now)$('heart').setAttribute('aria-pressed',on);if(live)post()};
    figs.forEach((f,i)=>{paint(i+1);f.querySelector('.love').onclick=()=>turn(i+1,!mine.has(i+1));f.querySelector('a').onclick=e=>{if(e.metaKey||e.ctrlKey||e.shiftKey)return;e.preventDefault();open(i+1)}});
    $('only').onclick=()=>{const on=document.body.classList.toggle('only');$('only').setAttribute('aria-pressed',on);$('only').setAttribute('aria-label',on?say.all:say.only);count();if(on)$('grid').scrollIntoView({block:'start'})};

    // One photo after the other. Only those nearby are loaded.
    const track=$('track'),view=$('view');let now=0,shown=[],leaves=[],back=null;
    const load=i=>{for(let k=i-1;k<=i+2;k++){const l=leaves[k];if(l&&!l.firstChild){const n=shown[k],s=new Image(),b=new Image();s.src='small/'+name(n);s.alt='';b.src='photos/'+name(n);b.alt=figs[n-1].querySelector('img').alt;b.decoding='async';b.style.opacity=0;b.onload=()=>{b.style.opacity=1;s.remove()};l.append(s,b)}}for(let k=0;k<leaves.length;k++)if(Math.abs(k-i)>6&&leaves[k].firstChild)leaves[k].replaceChildren()};
    const name=n=>String(n).padStart(4,'0')+'.jpg';
    const show=i=>{i=Math.max(0,Math.min(i,shown.length-1));now=shown[i];$('at').textContent=now+' / '+figs.length;$('heart').setAttribute('aria-pressed',mine.has(now));$('heart').setAttribute('aria-label',say.love+', '+now);$('prev').style.visibility=i?'':'hidden';$('next').style.visibility=i<shown.length-1?'':'hidden';load(i)};
    const place=()=>shown.indexOf(now);
    const open=n=>{back=document.activeElement;shown=figs.map((f,i)=>i+1).filter(k=>!document.body.classList.contains('only')||mine.has(k)||k===n);leaves=shown.map(()=>{const d=document.createElement('div');d.className='leaf';return d});track.replaceChildren(...leaves);view.hidden=false;view.classList.remove('calm');document.body.classList.add('open');now=n;track.scrollLeft=place()*track.clientWidth;show(place());history.pushState({view:1},'');$('shut').focus({preventScroll:true})};
    const shut=()=>{if(view.hidden)return;view.hidden=true;document.body.classList.remove('open');const f=figs[now-1],n=now;now=0;track.replaceChildren();leaves=[];const r=f.getBoundingClientRect();if(r.bottom<60||r.top>innerHeight)f.scrollIntoView({block:'center'});(back||f.querySelector('a')).focus({preventScroll:true})};
    addEventListener('popstate',shut);
    const leave=()=>{if(!view.hidden)history.back()};
    $('shut').onclick=leave;
    let wait=0;track.addEventListener('scroll',()=>{if(!wait)wait=requestAnimationFrame(()=>{wait=0;if(view.hidden)return;const i=Math.round(track.scrollLeft/track.clientWidth);if(shown[i]&&shown[i]!==now)show(i)})},{passive:true});
    addEventListener('resize',()=>{if(!view.hidden)track.scrollLeft=place()*track.clientWidth});
    const go=d=>{const i=place()+d;if(i<0||i>=shown.length)return;const calm=matchMedia('(prefers-reduced-motion:reduce)').matches;track.scrollTo({left:i*track.clientWidth,behavior:calm?'auto':'smooth'});if(calm)show(i)};
    $('prev').onclick=()=>go(-1);$('next').onclick=()=>go(1);
    $('heart').onclick=()=>turn(now,!mine.has(now));
    const love=()=>{if(!mine.has(now))turn(now,true);const b=$('burst');b.classList.remove('go1');void b.offsetWidth;b.classList.add('go1')};
    // Two quick taps give a heart, one shows or hides the buttons.
    let last=0,tap;track.addEventListener('click',()=>{const t=Date.now();if(t-last<320){last=0;clearTimeout(tap);love()}else{last=t;tap=setTimeout(()=>view.classList.toggle('calm'),330)}});
    addEventListener('keydown',e=>{if(view.hidden||$('sheet').open)return;if(e.key==='ArrowRight')go(1);else if(e.key==='ArrowLeft')go(-1);else if(e.key==='Escape')leave();else if((e.key===' '&&e.target.tagName!=='BUTTON')||e.key==='f')turn(now,!mine.has(now));else return;e.preventDefault()});

    // What goes back to the photographer.
    const text=()=>{const n=$('note').value.trim();return '♥ '+mine.size+' / '+figs.length+(say.title?' · '+say.title:'')+'\nphotery '+id+'/'+who+': '+short(list())+(n?'\n\n'+n:'')};
    const links=()=>{const t=encodeURIComponent(text());$('wa').href='https://wa.me/'+phone+'?text='+t;$('mail').href='mailto:?subject='+encodeURIComponent('♥ '+(say.title||say.photos))+'&body='+t};
    $('send').onclick=()=>{$('sum').textContent=mine.size+' / '+figs.length;$('ways').hidden=live;$('said').textContent=live?say.live:'';links();const s=$('sheet');s.showModal?s.showModal():s.setAttribute('open','')};
    $('note').oninput=links;
    $('bye').onclick=()=>$('sheet').close();
    $('sheet').onclick=e=>{if(e.target===$('sheet'))$('sheet').close()};
    $('copy').onclick=async()=>{const t=text();let ok=false;try{await navigator.clipboard.writeText(t);ok=true}catch{const a=document.createElement('textarea');a.value=t;$('sheet').append(a);a.select();try{ok=document.execCommand('copy')}catch{}a.remove()}$('said').textContent=ok?say.copied:t};
    $('file').onclick=()=>{const a=document.createElement('a');a.href=URL.createObjectURL(new Blob([text()],{type:'text/plain'}));a.download='favourites '+id+'.txt';a.click();setTimeout(()=>URL.revokeObjectURL(a.href),5000)};
    count();if(live&&mine.size)post();
    })();
    """#
}
