import json, os
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "project")
os.makedirs(OUT, exist_ok=True)
INK, SUB, ACC, SEL, LINE, SIDE = "#1d1d1f", "#5f6368", "#0a64d6", "#d4e3fb", "#e3e2e8", "#f3f2f7"
P = {
 "folder": '<path d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/>',
 "file": '<path d="M7 3h7l4 4v14H7z"/><path d="M14 3v4h4"/>',
 "link": '<path d="M10 14a4 4 0 0 0 6 0l3-3a4 4 0 0 0-6-6l-1 1"/><path d="M14 10a4 4 0 0 0-6 0l-3 3a4 4 0 0 0 6 6l1-1"/>',
 "snip": '<path d="M8 8l-4 4 4 4M16 8l4 4-4 4M13 6l-2 12"/>',
 "note": '<path d="M5 4h14v16H5z"/><path d="M8 9h8M8 13h8M8 17h5"/>',
 "check": '<path d="M5 12l5 5 9-10"/>',
 "search": '<circle cx="11" cy="11" r="6"/><path d="M16 16l4 4"/>',
 "mic": '<rect x="9" y="3" width="6" height="11" rx="3"/><path d="M5 11a7 7 0 0 0 14 0M12 18v3"/>',
 "copy": '<rect x="8" y="8" width="11" height="11" rx="2"/><path d="M5 15V6a2 2 0 0 1 2-2h9"/>',
}
def ic(n, c=SUB, s=16):
    return f'<svg aria-hidden="true" width="{s}" height="{s}" viewBox="0 0 24 24" fill="none" stroke="{c}" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" style="flex:none">{P[n]}</svg>'
def chip(t, bg="#ececf1", fg="#3c4043"):
    return f'<span style="font-size:11px;font-weight:500;background:{bg};color:{fg};border-radius:10px;padding:2px 8px;white-space:nowrap">{t}</span>'
def page(title, body, w=1080, h=720):
    return f'''<!doctype html>
<html lang="en"><head><meta charset="utf-8"><title>{title}</title><script src="./support.js"></script></head><body>
<x-dc><helmet><link href="https://fonts.googleapis.com/css2?family=Inter:wght@400;500;600;700&amp;family=Instrument+Serif&amp;family=JetBrains+Mono:wght@400;500&amp;display=swap" rel="stylesheet"><style>body{{margin:0}}button{{font-family:inherit}}</style></helmet>
{body}
</x-dc>
<script type="text/x-dc" data-dc-script data-props='{{"$preview":{{"width":{w},"height":{h}}}}}'>
class Component extends DCLogic {{ renderVals() {{ return {{}}; }} }}
</script></body></html>'''
def win(inner, w=1080, h=720):
    dots = "".join(f'<span style="width:12px;height:12px;border-radius:6px;background:{c}"></span>' for c in ("#ff5f57","#febc2e","#28c840"))
    return f'<div style="width:{w}px;height:{h}px;box-sizing:border-box;border-radius:12px;overflow:hidden;border:1px solid #c9c8ce;background:#fff;font-family:Inter,system-ui,sans-serif;color:{INK};font-size:13px;display:flex;flex-direction:column"><div style="height:38px;background:#ececf1;display:flex;align-items:center;gap:8px;padding:0 14px;flex:none">{dots}<span style="margin-left:14px;font-weight:600;color:{SUB}">TeamsWatcher</span></div><div style="flex:1;display:flex;min-height:0">{inner}</div></div>'
def side(active="Northwind"):
    def row(t, sel=False, ind=False):
        bg = SEL if sel else "transparent"
        col = ACC if sel else INK
        return f'<div style="padding:6px 10px;border-radius:6px;background:{bg};color:{col};font-weight:{500 if sel else 400};margin-left:{8 if ind else 0}px">{t}</div>'
    top = "".join(row(t) for t in ("Today","Meetings","Decisions","People","Topics","Weekly Digest"))
    projs = "".join(row(t, t == active, True) for t in ("Northwind","Contoso","Internal"))
    lab = f'<div style="font-size:11px;font-weight:600;color:{SUB};padding:14px 10px 4px;letter-spacing:.04em">PROJECTS</div>'
    return f'<div style="width:200px;flex:none;background:{SIDE};border-right:1px solid {LINE};padding:12px 10px;box-sizing:border-box;display:flex;flex-direction:column;gap:2px">{top}{lab}{projs}</div>'
TABS = ["Overview","Decisions","Open Questions","Action Items","Meetings","Resources","Tasks","Weekly Update"]
def head(active):
    tabs = "".join(
        f'<button style="border:0;background:transparent;padding:10px 10px;font-size:13px;color:{ACC if t==active else SUB};font-weight:{600 if t==active else 400};border-bottom:2px solid {ACC if t==active else "transparent"}">{t}</button>' for t in TABS)
    return f'<div style="padding:18px 24px 0;border-bottom:1px solid {LINE}"><div style="font-size:22px;font-weight:600">Northwind</div><div style="color:{SUB};margin:2px 0 10px">12 meetings · 4 people · last met Tuesday</div><div style="display:flex;gap:2px;margin-left:-10px">{tabs}</div></div>'
def sect(title, n, rows):
    return f'<div style="margin-bottom:14px"><div style="display:flex;justify-content:space-between;align-items:center;margin-bottom:4px"><span style="font-weight:600">{title} <span style="color:{SUB};font-weight:400">{n}</span></span><button style="border:0;background:transparent;color:{ACC};font-size:12px">Add</button></div>{rows}</div>'
def res(icn, name, sub, tag="", act=""):
    return f'<div style="display:flex;align-items:center;gap:10px;padding:7px 4px;border-top:1px solid #efeef3">{ic(icn)}<div style="flex:1;min-width:0"><div style="font-weight:500">{name}</div><div style="color:{SUB};font-size:12px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis">{sub}</div></div>{tag}{act}</div>'
def cbtn(t="Copy"):
    return f'<button style="display:flex;align-items:center;gap:4px;border:1px solid {LINE};background:#fff;border-radius:6px;padding:3px 8px;font-size:12px;color:{INK}">{ic("copy",INK,12)}{t}</button>'
boards, files = {}, {}
def add(name, title, body, x, y, w=1080, h=720, interactive=False):
    files[name] = page(title, body, w, h)
    boards[name] = {"x": x, "y": y, "w": w, "h": h, "title": title}

# 1 Resources
m = lambda n: chip(f"in {n} meetings", "#e8f0fd", "#0a4fa8")
left = (
 sect("Files &amp; folders", 3,
   res("folder","Cutover runbook","~/Documents/Northwind/Cutover",m(3)) +
   res("file","Statement of work v4.pdf","~/Documents/Northwind/Contracts/SOW-v4.pdf",m(2)) +
   res("file","Network diagram.png","~/Desktop/nw-network.png")) +
 sect("Links", 3,
   res("link","Status board","https://northwind.example/status",m(4)) +
   res("link","Staging environment","https://staging.northwind.example") +
   res("link","Shared drive","https://drive.example/northwind")) +
 sect("Snippets", 3,
   res("snip","Dial-in bridge","+1 555 0100 · code 4821 7733","",cbtn()) +
   res("snip","Staging login","user: nw-qa · password kept in Keychain","",cbtn()) +
   res("snip","Standard intro","Hi all, thanks for joining. Recording stays on this Mac…","",cbtn()))
)
right = (
 f'<div style="font-weight:600;margin-bottom:8px">Context notes</div>'
 f'<div style="background:#fffbea;border:1px solid #f0e2a8;border-radius:8px;padding:10px;line-height:1.45">Sponsor is Dana. Avoid Friday changes. Billing contact is Priya, not Marcus.</div>'
 f'<div style="font-weight:600;margin:18px 0 8px">Mentioned on calls</div>'
 f'<div style="color:{SUB};font-size:12px;line-height:1.5">TeamsWatcher spotted these in transcripts, by name only. It never opens your files.</div>'
 + "".join(f'<div style="padding:7px 0;border-top:1px solid #efeef3"><div style="font-weight:500">{a}</div><div style="color:{SUB};font-size:12px">{b}</div></div>' for a,b in (("Cutover runbook","Tue standup · 12:40"),("Status board","Tue standup · 04:10"),("Statement of work","Mar 3 review · 31:02")))
)
body1 = win(side() + f'<div style="flex:1;min-width:0;display:flex;flex-direction:column">{head("Resources")}<div style="flex:1;display:flex;gap:24px;padding:16px 24px;min-height:0"><div style="flex:1;min-width:0">{left}</div><div style="width:250px;flex:none">{right}</div></div></div>')
add("Main.dc.html", "Project resources: links, snippets, notes", body1, 0, 0)

# 2 Tasks list
def task(t, pri, labels, done=False, src=""):
    pc = {"High":("#fde8e6","#a1261b"),"Med":("#fff0d6","#8a4b00"),"Low":("#ececf1","#3c4043")}[pri]
    box = f'<span style="width:18px;height:18px;border-radius:4px;border:1.5px solid {"#0a64d6" if done else "#8a8a90"};background:{"#0a64d6" if done else "#fff"};display:flex;align-items:center;justify-content:center;flex:none">{ic("check","#fff",12) if done else ""}</span>'
    ttl = f'<span style="flex:1;{"text-decoration:line-through;color:"+SUB if done else "font-weight:500"}">{t}</span>'
    return f'<div style="display:flex;align-items:center;gap:10px;padding:9px 4px;border-top:1px solid #efeef3">{box}{ttl}{src}{"".join(chip(l) for l in labels)}{chip(pri,*pc)}</div>'
frm = lambda s: chip(f"from {s}", "#e8f0fd", "#0a4fa8")
sug = (f'<div style="background:#e8f0fd;border:1px solid #bcd3f5;border-radius:8px;padding:10px 12px;display:flex;align-items:center;gap:12px;margin-bottom:14px"><div style="flex:1"><b>3 action items from meetings</b> are not on your list yet.<div style="color:#3c4043;font-size:12px">Marcus: confirm the cutover window · You: send the revised SOW · Priya: share invoice template</div></div>'
       f'<button style="border:0;background:{ACC};color:#fff;border-radius:6px;padding:6px 12px;font-weight:500">Add all</button><button style="border:1px solid #9bbbea;background:#fff;color:{ACC};border-radius:6px;padding:6px 12px">Review</button></div>')
rows = (task("Confirm the cutover window with Marcus","High",["cutover"],False,frm("Tue standup")) + task("Send the revised statement of work","High",["contract"],False,frm("Mar 3 review")) +
        task("Update the status board after each test run","Med",["testing"]) + task("Ask Priya for the invoice template","Med",["billing"],False,frm("Mar 3 review")) +
        task("Archive the old network diagram","Low",[]) + task("Book the Friday review room","Low",["admin"]) +
        task("Share the dial-in bridge with the vendor","Med",["admin"],True) + task("Collect sign-off on the test plan","High",["testing"],True))
tb = (f'<div style="display:flex;gap:8px;align-items:center;margin-bottom:12px"><div style="display:flex;border:1px solid {LINE};border-radius:7px;overflow:hidden"><button style="border:0;background:{SEL};color:{ACC};padding:5px 12px;font-weight:500">List</button><button style="border:0;background:#fff;color:{SUB};padding:5px 12px">Board</button></div><span style="flex:1"></span>'
      f'<span style="color:{SUB}">Sort: Priority</span>{chip("testing")}{chip("contract")}{chip("billing")}<button style="border:0;background:{ACC};color:#fff;border-radius:6px;padding:6px 12px;font-weight:500">New task</button></div>')
body2 = win(side() + f'<div style="flex:1;min-width:0;display:flex;flex-direction:column">{head("Tasks")}<div style="padding:16px 24px">{sug}{tb}{rows}<div style="color:{SUB};margin-top:12px;font-size:12px">6 open · 2 done. No due dates, on purpose. Dated items stay in Reminders.</div></div></div>')
add("Tasks-list.dc.html", "Tasks (list)", body2, 1160, 0)

# 3 Kanban
def card(t, pri, labels, src=""):
    pc = {"High":("#fde8e6","#a1261b"),"Med":("#fff0d6","#8a4b00"),"Low":("#ececf1","#3c4043")}[pri]
    return f'<div style="background:#fff;border:1px solid {LINE};border-radius:8px;padding:10px;display:flex;flex-direction:column;gap:8px;box-shadow:0 1px 2px rgba(0,0,0,.05)"><div style="font-weight:500;line-height:1.35">{t}</div><div style="display:flex;gap:6px;flex-wrap:wrap">{chip(pri,*pc)}{"".join(chip(l) for l in labels)}{src}</div></div>'
def col(t, n, cards):
    return f'<div style="flex:1;min-width:0;background:{SIDE};border-radius:10px;padding:10px;display:flex;flex-direction:column;gap:8px"><div style="font-weight:600;padding:2px 2px 4px">{t} <span style="color:{SUB};font-weight:400">{n}</span></div>{cards}</div>'
kan = (col("To do",4, card("Confirm the cutover window with Marcus","High",["cutover"],frm("Tue")) + card("Send the revised statement of work","High",["contract"],frm("Mar 3")) + card("Ask Priya for the invoice template","Med",["billing"]) + card("Book the Friday review room","Low",["admin"])) +
       col("Doing",2, card("Update the status board after each test run","Med",["testing"]) + card("Archive the old network diagram","Low",[])) +
       col("Done",2, card("Share the dial-in bridge with the vendor","Med",["admin"]) + card("Collect sign-off on the test plan","High",["testing"])))
tb2 = tb.replace(f'<button style="border:0;background:{SEL};color:{ACC};padding:5px 12px;font-weight:500">List</button><button style="border:0;background:#fff;color:{SUB};padding:5px 12px">Board</button>', f'<button style="border:0;background:#fff;color:{SUB};padding:5px 12px">List</button><button style="border:0;background:{SEL};color:{ACC};padding:5px 12px;font-weight:500">Board</button>')
body3 = win(side() + f'<div style="flex:1;min-width:0;display:flex;flex-direction:column">{head("Tasks")}<div style="padding:16px 24px">{tb2}<div style="display:flex;gap:12px;align-items:flex-start">{kan}</div></div></div>')
add("Tasks-board.dc.html", "Tasks (board)", body3, 0, 840)

# 4 Search
def hit(icn, t, sub, proj):
    return f'<div style="display:flex;align-items:center;gap:10px;padding:7px 14px">{ic(icn)}<div style="flex:1"><div style="font-weight:500">{t}</div><div style="color:{SUB};font-size:12px">{sub}</div></div>{chip(proj)}</div>'
def grp(t): return f'<div style="font-size:11px;font-weight:600;color:{SUB};padding:10px 14px 2px;letter-spacing:.04em">{t}</div>'
pal = (f'<div style="width:640px;background:#fff;border-radius:12px;box-shadow:0 20px 60px rgba(0,0,0,.35);overflow:hidden;border:1px solid {LINE}">'
  f'<div style="display:flex;align-items:center;gap:10px;padding:14px;border-bottom:1px solid {LINE}">{ic("search",SUB,18)}<span style="font-size:16px">runbook</span><span style="flex:1"></span>'
  f'<div style="display:flex;border:1px solid {LINE};border-radius:7px;overflow:hidden"><button style="border:0;background:{SEL};color:{ACC};padding:4px 10px;font-weight:500">All projects</button><button style="border:0;background:#fff;color:{SUB};padding:4px 10px">Northwind</button></div></div>'
  + grp("RESOURCES") + hit("folder","Cutover runbook","~/Documents/Northwind/Cutover","Northwind") + hit("file","Rollback runbook.docx","~/Documents/Contoso/Ops","Contoso")
  + grp("MEETINGS") + hit("mic","Northwind standup, Tuesday","“…walk through the runbook before Friday…”","Northwind") + hit("mic","Contoso ops review","“…the rollback runbook still needs an owner…”","Contoso")
  + grp("DECISIONS AND TASKS") + hit("check","Decision: freeze the runbook on Thursday","Northwind standup · 12:40","Northwind") + hit("check","Assign an owner to the rollback runbook","Open task","Contoso")
  + f'<div style="padding:10px 14px;border-top:1px solid {LINE};color:{SUB};font-size:12px;background:#fafafc">Searches names, notes, transcripts and summaries. File contents are never read.</div></div>')
bgp = f'<div style="flex:1;background:#f7f7fa;position:relative;display:flex;align-items:flex-start;justify-content:center;padding-top:70px"><div style="position:absolute;inset:0;background:rgba(0,0,0,.18)"></div><div style="position:relative">{pal}</div></div>'
add("Search.dc.html", "Search across projects", win(side() + bgp), 1160, 840)

# 5 Live call
tr = "".join(f'<div style="margin-bottom:12px"><div style="font-size:11px;color:{SUB};font-weight:600">{w} · {t}</div><div style="line-height:1.45">{x}</div></div>' for w,t,x in (
 ("Marcus","12:38","So the cutover is still Friday night, assuming staging passes."),
 ("You","12:39","Right. Dana asked for the runbook to be frozen first."),
 ("Marcus","12:40","I’ll send the bridge details. Can someone share the status board?"),
 ("Priya","12:41","One sec, pulling it up.")))
live_l = f'<div style="flex:1;min-width:0;padding:16px 22px;border-right:1px solid {LINE}"><div style="display:flex;align-items:center;gap:8px;margin-bottom:14px"><span style="width:9px;height:9px;border-radius:5px;background:#d93025"></span><span style="font-weight:600;font-size:16px">Northwind standup</span><span style="color:{SUB}">12:41 · recording on this Mac</span></div>{tr}<div style="margin-top:16px;border:1px solid {LINE};border-radius:8px;padding:10px;background:#f7f9fe"><b>Heard:</b> “status board”, “runbook”. Both are in the Northwind Space, one click away.</div></div>'
def lrow(icn, t, btn): return f'<div style="display:flex;align-items:center;gap:8px;padding:6px 0;border-top:1px solid #efeef3">{ic(icn)}<span style="flex:1;font-weight:500">{t}</span>{btn}</div>'
ob = lambda t: f'<button style="border:1px solid {LINE};background:#fff;border-radius:6px;padding:3px 8px;font-size:12px">{t}</button>'
sp = (f'<div style="width:320px;flex:none;background:{SIDE};padding:16px;box-sizing:border-box"><div style="display:flex;align-items:center;gap:8px;margin-bottom:12px"><span style="font-weight:600;font-size:15px">Northwind Space</span><span style="flex:1"></span>{chip("matched from calendar")}</div>'
  f'<div style="font-size:11px;font-weight:600;color:{SUB};margin:4px 0">MENTIONED NOW</div>{lrow("link","Status board",ob("Open"))}{lrow("folder","Cutover runbook",ob("Reveal"))}'
  f'<div style="font-size:11px;font-weight:600;color:{SUB};margin:14px 0 4px">SNIPPETS</div>{lrow("snip","Dial-in bridge",cbtn())}{lrow("snip","Standard intro",cbtn())}'
  f'<div style="font-size:11px;font-weight:600;color:{SUB};margin:14px 0 4px">OPEN TASKS</div>{lrow("check","Confirm the cutover window",ob("Done"))}{lrow("check","Send the revised SOW",ob("Done"))}'
  f'<div style="margin-top:14px;background:#fffbea;border:1px solid #f0e2a8;border-radius:8px;padding:8px 10px;font-size:12px;line-height:1.4">Sponsor is Dana. Avoid Friday changes.</div></div>')
add("Live-call.dc.html", "Live call with Space panel", win(live_l + sp), 0, 1680)

# ---------- round 2 ----------
def side2(active, extra=()):
    def row(t, sel=False, ind=False):
        bg = SEL if sel else "transparent"; col = ACC if sel else INK
        return f'<div style="padding:6px 10px;border-radius:6px;background:{bg};color:{col};font-weight:{500 if sel else 400};margin-left:{8 if ind else 0}px">{t}</div>'
    top = "".join(row(t, t == active) for t in ("Today","Waiting On","Meetings","Decisions","People","Topics","Weekly Digest"))
    projs = "".join(row(t, t == active, True) for t in ("Northwind","Contoso","Internal"))
    lab = f'<div style="font-size:11px;font-weight:600;color:{SUB};padding:14px 10px 4px;letter-spacing:.04em">PROJECTS</div>'
    return f'<div style="width:200px;flex:none;background:{SIDE};border-right:1px solid {LINE};padding:12px 10px;box-sizing:border-box;display:flex;flex-direction:column;gap:2px">{top}{lab}{projs}</div>'
def ph(title, sub, right=""):
    return f'<div style="padding:18px 24px 14px;border-bottom:1px solid {LINE};display:flex;align-items:flex-end;gap:12px"><div style="flex:1"><div style="font-size:22px;font-weight:600">{title}</div><div style="color:{SUB};margin-top:2px">{sub}</div></div>{right}</div>'
def btn(t, primary=False):
    if primary: return f'<button style="border:0;background:{ACC};color:#fff;border-radius:6px;padding:6px 12px;font-weight:500">{t}</button>'
    return f'<button style="border:1px solid {LINE};background:#fff;color:{INK};border-radius:6px;padding:5px 11px">{t}</button>'
def main(inner): return f'<div style="flex:1;min-width:0;display:flex;flex-direction:column">{inner}</div>'
def lab(t): return f'<div style="font-size:11px;font-weight:600;color:{SUB};letter-spacing:.04em;margin:0 0 6px">{t}</div>'
def age(d):
    bg, fg = ("#fde8e6","#a1261b") if d >= 10 else (("#fff0d6","#8a4b00") if d >= 5 else ("#ececf1","#3c4043"))
    return chip(f"{d} days", bg, fg)
def avatar(n, c="#c9d9f5"):
    return f'<span style="width:30px;height:30px;border-radius:15px;background:{c};display:flex;align-items:center;justify-content:center;font-weight:600;color:#1d3f7a;flex:none">{n[0]}</span>'

# 6 Waiting on
def wrow(who, t, src, d):
    return f'<div style="display:flex;align-items:center;gap:10px;padding:8px 4px;border-top:1px solid #efeef3"><div style="flex:1;min-width:0"><div style="font-weight:500">{t}</div><div style="color:{SUB};font-size:12px">{src}</div></div>{age(d)}{btn("Draft nudge")}</div>'
def wgrp(who, n, rows):
    return f'<div style="margin-bottom:12px"><div style="display:flex;align-items:center;gap:10px;margin-bottom:2px">{avatar(who)}<b>{who}</b><span style="color:{SUB}">{n} waiting</span></div>{rows}</div>'
wl = (wgrp("Marcus",2, wrow("Marcus","Confirm the cutover window","Northwind standup · Tue",3)+wrow("Marcus","Send the bridge details","Northwind standup · Mar 3",9)) +
      wgrp("Priya",1, wrow("Priya","Share the invoice template","Contract review · Feb 24",14)) +
      wgrp("Dana",1, wrow("Dana","Sign off on the test plan","Kickoff · Feb 18",7)))
draft = (f'<div style="width:300px;flex:none;border-left:1px solid {LINE};background:#fafafc;padding:16px;box-sizing:border-box">{lab("DRAFT NUDGE TO PRIYA")}'
  f'<div style="background:#fff;border:1px solid {LINE};border-radius:8px;padding:12px;line-height:1.5">Hi Priya, quick follow-up from our Feb 24 contract review. Could you share the invoice template when you get a moment? It is the last thing blocking the billing setup.<br><br>Thanks!</div>'
  f'<div style="display:flex;gap:8px;margin-top:12px">{btn("Copy",True)}{btn("Open in Mail")}{btn("Shorter")}</div>'
  f'<div style="color:{SUB};font-size:12px;margin-top:12px;line-height:1.4">Written on this Mac from the meeting summary. Nothing is sent until you send it.</div></div>')
add("Waiting-on.dc.html","Waiting on",win(side2("Waiting On")+main(ph("Waiting On","5 items owed to you by 3 people",btn("Draft all nudges"))+f'<div style="flex:1;display:flex;min-height:0"><div style="flex:1;padding:16px 24px;min-width:0">{wl}</div>{draft}</div>')),0,2520)

# 7 Backlinks
notes = (f'<div style="line-height:1.7;font-size:14px">Cutover checklist review. <span style="background:#e8f0fd;color:#0a4fa8;border-radius:5px;padding:1px 6px;font-weight:500">[[Priya]]</span> owns billing, so route invoices to her. '
  f'Freeze the <span style="background:#e8f0fd;color:#0a4fa8;border-radius:5px;padding:1px 6px;font-weight:500">[[Cutover runbook]]</span> on Thursday. Ask <span style="background:#e8f0fd;color:#0a4fa8;border-radius:5px;padding:1px 6px;font-weight:500">[[Marcus]]</span> about the window. '
  f'<span style="color:{SUB}">[[</span><span style="border-bottom:2px solid {ACC}">Sta</span></div>')
sugg = (f'<div style="width:220px;border:1px solid {LINE};border-radius:8px;box-shadow:0 6px 20px rgba(0,0,0,.15);background:#fff;margin-top:6px;overflow:hidden">'
  + "".join(f'<div style="padding:6px 10px;display:flex;gap:8px;align-items:center;background:{SEL if i==0 else "#fff"}">{ic(n)}<span>{t}</span></div>' for i,(n,t) in enumerate((("link","Status board"),("folder","Staging environment"),("note","Statement of work v4"))))+'</div>')
def bl(t, sub, proj): return f'<div style="padding:8px 4px;border-top:1px solid #efeef3"><div style="display:flex;gap:8px;align-items:center"><b style="flex:1">{t}</b>{chip(proj)}</div><div style="color:{SUB};font-size:12px;margin-top:2px">{sub}</div></div>'
bpanel = (f'<div style="width:300px;flex:none;border-left:1px solid {LINE};background:#fafafc;padding:16px;box-sizing:border-box">{lab("LINKED MENTIONS · PRIYA")}'
  + bl("Contract review · Feb 24","“Priya will own the invoice template.”","Northwind") + bl("Billing sync · Feb 11","“Priya asked to move invoicing to the 5th.”","Northwind") + bl("Your note · Cutover review","[[Priya]] owns billing, so route invoices to her.","Northwind") + bl("Task · Ask Priya for the template","Open","Northwind")
  + f'<div style="color:{SUB};font-size:12px;margin-top:10px">Also linked from 2 decisions and 1 Space note.</div></div>')
add("Backlinks.dc.html","Backlinks and [[links]]",win(side2("Meetings")+main(ph("Cutover review","Northwind · Tue 12:30 · Your notes",btn("Share"))+f'<div style="flex:1;display:flex;min-height:0"><div style="flex:1;padding:20px 24px;min-width:0">{lab("NOTES")}{notes}{sugg}<div style="color:{SUB};font-size:12px;margin-top:14px">Type [[ to link a person, resource, task or meeting.</div></div>{bpanel}</div>')),1160,2520)

# 8 Project health
def health(name, st, bg, fg, why):
    return f'<div style="flex:1;border:1px solid {LINE};border-radius:10px;padding:14px;display:flex;flex-direction:column;gap:8px"><div style="display:flex;align-items:center;gap:8px"><b style="font-size:15px;flex:1">{name}</b>{chip(st+" ▾",bg,fg)}</div><div style="color:{SUB};line-height:1.45">{why}</div></div>'
rs = "".join(f'<div style="display:flex;gap:10px;align-items:center;padding:8px 4px;border-top:1px solid #efeef3"><span style="width:8px;height:8px;border-radius:4px;background:{c};flex:none"></span><div style="flex:1"><b>{t}</b><div style="color:{SUB};font-size:12px">{s}</div></div>{btn("Open")}</div>' for c,t,s in (("#d93025","The same question came up in 3 meetings","“Who signs off on the cutover?” Feb 18, Feb 25, Mar 3"),("#e37400","4 action items are more than 7 days old","Marcus 2, Priya 1, Dana 1"),("#5f6368","Next meeting is not scheduled","Last met Tuesday. The usual weekly slot is empty.")))
bars = "".join(f'<div style="width:22px;height:{h}px;background:{c};border-radius:3px"></div>' for h,c in ((46,"#9bbbea"),(40,"#9bbbea"),(34,"#9bbbea"),(28,"#e8a090"),(22,"#e8a090"),(14,"#d93025")))
body8 = (head("Overview").replace("Northwind</div><div", 'Northwind</div><div',1) +
  f'<div style="padding:16px 24px"><div style="display:flex;gap:14px;margin-bottom:16px">'
  + health("Northwind","At risk","#fde8e6","#a1261b","4 items older than 7 days · 1 question raised in 3 meetings")
  + health("Contoso","On track","#e3f4e8","#14612b","Nothing overdue · 6 decisions this month")
  + health("Internal","Stalled","#ececf1","#3c4043","No meeting in 5 weeks · 2 items open") + '</div>'
  + f'<div style="display:flex;gap:24px"><div style="flex:1">{lab("FACTS FOR NORTHWIND · STATUS ABOVE IS SET BY YOU")}{rs}</div><div style="width:230px;flex:none">{lab("OPEN ITEMS, LAST 6 WEEKS")}<div style="display:flex;gap:8px;align-items:flex-end;height:60px">{bars}</div><div style="color:{SUB};font-size:12px;margin-top:8px;line-height:1.4">Rising since mid-February. Computed on this Mac from your summaries and action items.</div></div></div></div>')
add("Project-health.dc.html","Project status (set by you)",win(side2("Northwind")+main(body8)),2320,2520)

# 9 Snippet placeholders
def var(k, v): return f'<div style="display:flex;padding:6px 0;border-top:1px solid #efeef3"><code style="width:130px;color:#0a4fa8">{k}</code><span style="color:{SUB}">{v}</span></div>'
vchip = lambda t: f'<span style="background:#e8f0fd;color:#0a4fa8;border-radius:5px;padding:0 5px;font-family:ui-monospace,Menlo,monospace;font-size:12px">{t}</span>'
tmpl = f'<div style="border:1px solid {LINE};border-radius:8px;padding:12px;line-height:1.7">Hi {vchip("{attendees}")}, thanks for joining the {vchip("{meeting}")} on {vchip("{date}")}.<br>Notes and next steps will come from me within the day. For {vchip("{project}")} questions, use the status board: {vchip("{link:Status board}")}</div>'
prev = f'<div style="border:1px solid #bcd3f5;background:#f7f9fe;border-radius:8px;padding:12px;line-height:1.7">Hi Marcus, Priya and Dana, thanks for joining the Cutover review on Tuesday, March 4.<br>Notes and next steps will come from me within the day. For Northwind questions, use the status board: https://northwind.example/status</div>'
sn = (f'<div style="flex:1;padding:18px 24px;min-width:0"><div style="display:flex;align-items:center;gap:8px;margin-bottom:12px"><b style="font-size:16px">Standard intro</b>{chip("Northwind Space")}<span style="flex:1"></span>{btn("Delete")}{btn("Done",True)}</div>{lab("TEMPLATE")}{tmpl}<div style="height:16px"></div>{lab("PREVIEW FOR YOUR NEXT MEETING")}{prev}<div style="display:flex;gap:8px;margin-top:14px">{cbtn("Copy filled in")}{btn("Copy as template")}</div></div>'
  f'<div style="width:290px;flex:none;border-left:1px solid {LINE};background:#fafafc;padding:18px;box-sizing:border-box">{lab("PLACEHOLDERS")}'
  + var("{date}","Meeting date, long form") + var("{time}","Start time") + var("{meeting}","Meeting title") + var("{attendees}","Names from the calendar invite") + var("{project}","This Space’s name") + var("{link:Name}","A link from this Space") + var("{clipboard}","What you last copied") + '</div>')
add("Snippet-placeholders.dc.html","Snippet placeholders",win(side()+main(head("Resources")+f'<div style="flex:1;display:flex;min-height:0">{sn}</div>')),0,3360)

# 10 Cadence
def pr(n, role, last, pct, quiet=False, goal=""):
    c = "#d93025" if quiet else "#0a64d6"
    return (f'<div style="display:flex;align-items:center;gap:12px;padding:9px 4px;border-top:1px solid #efeef3">{avatar(n)}<div style="width:150px"><b>{n}</b><div style="color:{SUB};font-size:12px">{role}</div></div>'
            f'<div style="flex:1"><div style="height:6px;background:#ececf1;border-radius:3px"><div style="width:{pct}%;height:6px;background:{c};border-radius:3px"></div></div><div style="color:{SUB};font-size:12px;margin-top:3px">Last spoke {last}{goal}</div></div>'
            f'{chip("Going quiet","#fde8e6","#a1261b") if quiet else ""}{btn("Remind me") if quiet else ""}</div>')
cad = (f'<div style="background:#fff0d6;border:1px solid #f0d49a;border-radius:8px;padding:10px 12px;margin-bottom:14px"><b>2 people are going quiet.</b> You usually talk to Priya every 2 weeks, and it has been 6.</div>'
  + pr("Priya","Billing, Northwind","6 weeks ago",92,True," · usually every 2 weeks") + pr("Jordan","Platform, Contoso","5 weeks ago",70,True," · usually monthly")
  + pr("Marcus","Delivery, Northwind","Tuesday",12,False," · usually weekly") + pr("Dana","Sponsor, Northwind","9 days ago",30,False," · usually every 2 weeks") + pr("Sam","Design, Internal","2 weeks ago",35,False," · usually every 2 weeks"))
add("Relationship-cadence.dc.html","Relationship cadence",win(side2("People")+main(ph("People","14 people across 3 projects",btn("Set cadence"))+f'<div style="padding:16px 24px">{cad}</div>')),1160,3360)

# 11 Resurfacing
def rv(t, sub, kind):
    return f'<div style="border:1px solid {LINE};border-radius:10px;padding:14px;margin-bottom:10px"><div style="display:flex;gap:8px;align-items:center;margin-bottom:4px">{chip(kind,"#e8f0fd","#0a4fa8")}<span style="color:{SUB};font-size:12px">{sub}</span></div><div style="font-size:15px;font-weight:500;line-height:1.4;margin-bottom:10px">{t}</div><div style="display:flex;gap:8px">{btn("Still true")}{btn("It changed")}{btn("Snooze 2 weeks")}</div></div>'
rvs = (rv("“We will freeze the runbook every Thursday before a cutover.”","Decided 3 months ago · Northwind","Decision")
  + rv("“Who owns the rollback plan?” Asked twice, never answered.","Open for 9 weeks · Contoso","Open question")
  + rv("“Billing moves to the 5th of the month.”","Decided 3 months ago · Northwind","Decision"))
add("Resurfacing.dc.html","Monday resurfacing",win(side2("Today")+main(ph("Revisit","Monday · 3 things worth a second look",btn("Turn off Mondays"))+f'<div style="padding:16px 24px;max-width:640px">{rvs}<div style="color:{SUB};font-size:12px">Chosen on this Mac from older summaries. “It changed” opens the decision so you can edit it.</div></div>')),2320,3360)

# 12 Automation
def setside(a):
    items = ("General","Recording","Calendar","Projects","Automation","Export")
    return f'<div style="width:190px;flex:none;background:{SIDE};border-right:1px solid {LINE};padding:12px 10px;box-sizing:border-box;display:flex;flex-direction:column;gap:2px">' + "".join(f'<div style="padding:6px 10px;border-radius:6px;background:{SEL if t==a else "transparent"};color:{ACC if t==a else INK};font-weight:{500 if t==a else 400}">{t}</div>' for t in items) + '</div>'
def url(u, d): return f'<div style="display:flex;align-items:center;gap:10px;padding:8px 0;border-top:1px solid #efeef3"><code style="color:#0a4fa8;flex:1">{u}</code><span style="color:{SUB};width:200px">{d}</span>{cbtn()}</div>'
def sc(t, d): return f'<div style="display:flex;align-items:center;gap:10px;padding:8px 0;border-top:1px solid #efeef3"><b style="width:190px">{t}</b><span style="color:{SUB};flex:1">{d}</span></div>'
auto = (f'<div style="padding:20px 28px;overflow:hidden"><div style="font-size:18px;font-weight:600;margin-bottom:4px">Automation</div><div style="color:{SUB};margin-bottom:16px">Run TeamsWatcher from Shortcuts, Raycast, Alfred or a script. Everything stays on this Mac.</div>'
  + lab("URL SCHEME") + url("teamswatcher://ask?project=Northwind&amp;q=…","Ask a question") + url("teamswatcher://record?kind=memo","Start a voice memo") + url("teamswatcher://task?project=Northwind&amp;title=…","Add a task") + url("teamswatcher://open?meeting=latest","Open the latest meeting")
  + f'<div style="height:16px"></div>{lab("SHORTCUTS ACTIONS")}' + sc("Ask a project","Returns the answer as text") + sc("Get open items","Open tasks or items owed, by person or project") + sc("Add a task","Adds to a project’s Tasks") + sc("Start or stop recording","Call, in-person or memo")
  + f'<div style="display:flex;gap:8px;margin-top:14px">{btn("Open in Shortcuts",True)}{btn("Test a URL")}<span style="flex:1"></span><span style="color:{SUB};align-self:center">Allow other apps to use these: <b style="color:{INK}">On</b></span></div></div>')
add("Automation.dc.html","Automation hooks",win(setside("Automation")+auto),0,4200)

# 13 Markdown export
def tr_(d, t, c=INK): return f'<div style="padding:2px 0 2px {d*16}px;color:{c}">{t}</div>'
tree = (f'<div style="border:1px solid {LINE};border-radius:8px;background:#fafafc;padding:12px;font-family:ui-monospace,Menlo,monospace;font-size:12px;line-height:1.5">'
  + tr_(0,"TeamsWatcher/") + tr_(1,"Northwind/") + tr_(2,"2026-03-04 Cutover review.md") + tr_(2,"2026-02-25 Weekly sync.md") + tr_(2,"Decisions.md") + tr_(2,"Tasks.md") + tr_(2,"Resources.md")
  + tr_(1,"Contoso/") + tr_(1,"People/") + tr_(2,"Priya.md") + tr_(1,"Weekly Digest/") + '</div>')
def tog(t, d, on=True):
    k = f'<span style="width:34px;height:20px;border-radius:10px;background:{ACC if on else "#c9c8ce"};position:relative;flex:none"><span style="position:absolute;top:2px;{"right" if on else "left"}:2px;width:16px;height:16px;border-radius:8px;background:#fff"></span></span>'
    return f'<div style="display:flex;align-items:center;gap:12px;padding:9px 0;border-top:1px solid #efeef3"><div style="flex:1"><b>{t}</b><div style="color:{SUB};font-size:12px">{d}</div></div>{k}</div>'
exp = (f'<div style="padding:20px 28px;display:flex;gap:28px"><div style="flex:1;min-width:0"><div style="font-size:18px;font-weight:600;margin-bottom:4px">Sync to a Markdown folder</div><div style="color:{SUB};margin-bottom:16px">Keep a plain-text copy that Obsidian, iA Writer or any editor can open.</div>'
  f'<div style="display:flex;gap:8px;align-items:center;margin-bottom:14px"><div style="flex:1;border:1px solid {LINE};border-radius:7px;padding:6px 10px">~/Documents/TeamsWatcher</div>{btn("Choose…")}</div>'
  + tog("Keep it up to date","Rewrites a meeting’s file when its summary changes") + tog("Use [[links]] for people and resources","So Obsidian shows a graph") + tog("Include transcripts","Adds the full text under each summary",False) + tog("Include audio","Never by default",False)
  + f'<div style="display:flex;gap:8px;margin-top:14px">{btn("Sync now",True)}<span style="color:{SUB};align-self:center">Last synced 2 minutes ago · 148 files</span></div></div><div style="width:300px;flex:none">{lab("WHAT YOU GET")}{tree}</div></div>')
add("Markdown-export.dc.html","Markdown export",win(setside("Export")+exp),1160,4200)

# ---------- round 3: softer card style ----------
BG3 = "#f4f3f8"
def side3(active, counts=None):
    counts = counts or {"Today":4,"Waiting On":5,"Meetings":12,"Decisions":18,"People":14}
    def row(t, n="", sel=False, ind=False):
        bg = "#fff" if sel else "transparent"; col = ACC if sel else INK
        sh = "box-shadow:0 1px 3px rgba(0,0,0,.08);" if sel else ""
        return f'<div style="display:flex;align-items:center;padding:6px 10px;border-radius:8px;background:{bg};{sh}color:{col};font-weight:{500 if sel else 400};margin-left:{8 if ind else 0}px"><span style="flex:1">{t}</span><span style="color:{SUB};font-size:12px">{n}</span></div>'
    top = "".join(row(t, counts.get(t,""), t==active) for t in ("Today","Waiting On","Meetings","Decisions","People"))
    projs = "".join(row(t, n, t==active, True) for t,n in (("Northwind",6),("Contoso",2),("Internal",1)))
    s = f'<div style="display:flex;align-items:center;gap:8px;background:#fff;border:1px solid {LINE};border-radius:8px;padding:6px 10px;color:{SUB};margin-bottom:10px">{ic("search",SUB,14)}<span style="flex:1">Search</span><span style="font-size:12px">⌘K</span></div>'
    lb = f'<div style="font-size:11px;font-weight:600;color:{SUB};padding:14px 10px 4px;letter-spacing:.04em">PROJECTS</div>'
    ft = f'<div style="margin-top:auto;color:{SUB};font-size:11px;line-height:1.4;padding:8px 10px">Everything stays on this Mac. Last import 19:04.</div>'
    return f'<div style="width:210px;flex:none;background:{SIDE};border-right:1px solid {LINE};padding:12px 10px;box-sizing:border-box;display:flex;flex-direction:column;gap:2px">{s}{top}{lb}{projs}{ft}</div>'
def pill(t): return f'<span style="border:1px solid {LINE};background:#fff;border-radius:16px;padding:5px 12px;font-weight:500">{t}</span>'
def topbar(title, sub):
    return f'<div style="display:flex;align-items:center;gap:10px;margin-bottom:14px"><div style="flex:1"><div style="font-size:22px;font-weight:600">{title}</div><div style="color:{SUB};margin-top:2px">{sub}</div></div>{pill("Display")}{pill("Insights")}</div>'
def band(title, n, est, bg, bd, fg, rows, act=""):
    return (f'<div style="background:{bg};border:1px solid {bd};border-radius:14px;padding:10px 12px 8px;margin-bottom:12px"><div style="display:flex;align-items:center;gap:8px;margin-bottom:8px"><b style="color:{fg}">{title}</b>{chip(n,"#fff",fg)}<span style="color:{fg};font-size:12px">{est}</span><span style="flex:1"></span><span style="color:{fg};font-size:12px;font-weight:500">{act}</span></div>'
            f'<div style="background:#fff;border-radius:10px;padding:0 10px">{rows}</div></div>')
def trow(t, chips, first=False, cb=True):
    box = '<span style="width:16px;height:16px;border-radius:8px;border:1.5px solid #8a8a90;flex:none"></span>' if cb else ""
    bt = "" if first else "border-top:1px solid #efeef3;"
    return f'<div style="display:flex;align-items:center;gap:10px;padding:9px 0;{bt}">{box}<div style="flex:1;min-width:0"><div style="font-weight:500">{t}</div><div style="display:flex;gap:6px;margin-top:4px;flex-wrap:wrap">{chips}</div></div></div>'
def ring(pct, big, small, color="#0a64d6"):
    d = round(pct * 2.136)
    return (f'<div style="display:flex;align-items:center;gap:14px"><svg role="img" aria-label="{pct} percent" width="84" height="84" viewBox="0 0 84 84"><circle cx="42" cy="42" r="34" fill="none" stroke="#e6e5ec" stroke-width="9"/>'
            f'<circle cx="42" cy="42" r="34" fill="none" stroke="{color}" stroke-width="9" stroke-linecap="round" stroke-dasharray="{d} 214" transform="rotate(-90 42 42)"/><text x="42" y="47" text-anchor="middle" font-size="16" font-weight="600" fill="{INK}" font-family="Inter,system-ui,sans-serif">{pct}%</text></svg>'
            f'<div><div style="font-weight:600;font-size:15px">{big}</div><div style="color:{SUB};font-size:12px;margin-top:2px">{small}</div></div></div>')
def bars(vals, labels, hi=None):
    mx = max(vals)
    b = "".join(f'<div style="flex:1;display:flex;flex-direction:column;align-items:center;gap:4px;justify-content:flex-end"><div style="width:100%;height:{max(4,round(v/mx*54))}px;background:{"#d93025" if i==hi else "#9aa3b5"};border-radius:3px"></div><span style="font-size:10px;color:{SUB}">{labels[i]}</span></div>' for i,v in enumerate(vals))
    return f'<div style="display:flex;gap:6px;align-items:flex-end;height:78px">{b}</div>'
def card3(label, inner):
    h = ""
    if label:
        h = '<div style="font-size:11px;font-weight:600;color:' + SUB + ';letter-spacing:.04em;margin-bottom:8px">' + label + '</div>'
    return f'<div style="background:#fff;border:1px solid {LINE};border-radius:12px;padding:12px 14px;margin-bottom:12px">{h}{inner}</div>'
def shell3(active, content, panel):
    return win(side3(active) + f'<div style="flex:1;min-width:0;background:{BG3};padding:18px 20px;box-sizing:border-box;display:flex;gap:16px"><div style="flex:1;min-width:0">{content}</div><div style="width:270px;flex:none">{panel}</div></div>')
src = lambda s: chip(f"from {s}", "#e8f0fd", "#0a4fa8")
who = lambda w: chip(w, "#ececf1", "#3c4043")
def kv(rows): return "".join(f'<div style="display:flex;justify-content:space-between;padding:4px 0"><span>{n}</span><span style="color:{SUB}">{d}</span></div>' for n,d in rows)
def cta(t): return f'<button style="width:100%;border:0;background:{ACC};color:#fff;border-radius:20px;padding:10px;font-weight:600">{t}</button>'

stale = (trow("Share the invoice template", who("Priya")+age(14)+src("Contract review"), True, False) + trow("Send the bridge details", who("Marcus")+age(9)+src("Standup, Mar 3"), False, False) + trow("Sign off on the test plan", who("Dana")+age(7)+src("Kickoff"), False, False))
recent = trow("Confirm the cutover window", who("Marcus")+age(3)+src("Standup, Tue"), True, False) + trow("Review the revised SOW", who("Dana")+age(1)+src("Standup, Tue"), False, False)
cA = topbar("Waiting On","5 items owed to you by 3 people") + band("Going stale","3","over 7 days","#fdeeed","#f4c9c5","#a1261b",stale,"Nudge all") + band("Recent","2","this week","#eaf1fc","#c6d9f6","#0a4fa8",recent,"Nudge all")
pA = card3("", ring(40,"2 of 5 closed","This month")) + card3("SLOWEST TO REPLY", kv((("Priya","14 days"),("Marcus","6 days avg"),("Dana","4 days avg")))) + card3("ITEMS WAITING, LAST 7 DAYS", bars([3,3,4,4,5,5,5],["M","T","W","T","F","S","S"])) + cta("Draft nudges for 3 people")
add("Waiting-on-cards.dc.html","Waiting On (card style)",shell3("Waiting On",cA,pA),0,5340)

hi = trow("Confirm the cutover window with Marcus", chip("cutover")+src("Standup, Tue"), True) + trow("Send the revised statement of work", chip("contract")+src("Review, Mar 3")) + trow("Collect sign-off on the test plan", chip("testing"))
md = trow("Update the status board after each test run", chip("testing"), True) + trow("Ask Priya for the invoice template", chip("billing")+src("Review, Mar 3"))
lo = trow("Archive the old network diagram", "", True) + trow("Book the Friday review room", chip("admin"))
cB = topbar("Northwind tasks","7 open · 2 done") + band("High priority","3","","#fdeeed","#f4c9c5","#a1261b",hi,"Move all to Doing") + band("Medium","2","","#fff6e3","#f0dcae","#8a4b00",md) + band("Low","2","","#eef0f4","#d6d9e0","#3c4043",lo)
pB = card3("", ring(22,"2 of 9 done","This week")) + card3("OPEN BY LABEL", kv((("testing","3"),("contract","2"),("billing","1"),("admin","1")))) + card3("DONE, LAST 7 DAYS", bars([1,0,2,1,0,2,0],["M","T","W","T","F","S","S"])) + cta("Add task")
add("Tasks-cards.dc.html","Tasks (card style)",shell3("Northwind",cB,pB),1160,5340)

def hrow(t, s, first=False):
    bt = "" if first else "border-top:1px solid #efeef3;"
    return f'<div style="display:flex;align-items:center;gap:10px;padding:9px 0;{bt}"><div style="flex:1"><div style="font-weight:500">{t}</div><div style="color:{SUB};font-size:12px;margin-top:2px">{s}</div></div>{btn("Open")}</div>'
r1 = hrow("The same question came up in 3 meetings","“Who signs off on the cutover?” Feb 18, Feb 25, Mar 3",True) + hrow("4 action items are more than 7 days old","Marcus 2, Priya 1, Dana 1") + hrow("Next meeting is not scheduled","The usual weekly slot is empty")
r2 = hrow("Every decision this month has an owner","6 decisions, 0 open questions",True)
r3 = hrow("No meeting in 5 weeks","2 items still open",True)
cC = topbar("Project status","Status is set by you. The facts under each are the app’s.") + band("Northwind · At risk ▾","3 facts","","#fdeeed","#f4c9c5","#a1261b",r1) + band("Contoso · On track ▾","1 fact","","#e9f6ed","#bfe3c9","#14612b",r2) + band("Internal · Stalled ▾","1 fact","","#eef0f4","#d6d9e0","#3c4043",r3)
pC = card3("", ring(62,"Items closed","This month, Northwind","#d93025")) + card3("OPEN ITEMS, LAST 6 WEEKS", bars([8,9,11,12,14,17],["W1","W2","W3","W4","W5","W6"],5)) + card3("", f'<div style="color:{SUB};line-height:1.45">Computed on this Mac from your summaries and action items. Nothing is sent anywhere.</div>') + cta("Open Northwind")
add("Project-health-cards.dc.html","Project status (card style)",shell3("Northwind",cC,pC),2320,5340)

# ---------- round 4: email import ----------
OKBG, OKFG = "#e3f4e8", "#14612b"
def tile(n, t, bg, fg, sub=""):
    return f'<div style="flex:1;background:{bg};border-radius:10px;padding:10px 12px"><div style="font-size:24px;font-weight:600;color:{fg}">{n}</div><div style="color:{fg};font-weight:500">{t}</div><div style="color:{fg};font-size:12px;margin-top:2px">{sub}</div></div>'
def prow(n, t, w):
    return f'<div style="display:flex;align-items:center;gap:10px;margin:6px 0"><span style="width:90px">{n}</span><div style="flex:1;height:8px;background:#ececf1;border-radius:4px"><div style="width:{w}%;height:8px;background:{ACC};border-radius:4px"></div></div><span style="width:30px;text-align:right;color:{SUB}">{t}</span></div>'
sheet = (f'<div style="width:620px;background:#fff;border-radius:14px;box-shadow:0 20px 60px rgba(0,0,0,.35);border:1px solid {LINE};padding:20px 22px">'
  f'<div style="font-size:17px;font-weight:600">Import 257 emails</div><div style="color:{SUB};margin:2px 0 12px">Sorted in 41 seconds on this Mac. Nothing has been moved or deleted.</div>'
  f'<div style="height:8px;background:#ececf1;border-radius:4px;margin-bottom:14px"><div style="width:100%;height:8px;background:{ACC};border-radius:4px"></div></div>'
  f'<div style="display:flex;gap:10px">{tile("205","Filed","#e3f4e8","#14612b","automatically")}{tile("31","Needs review","#fff0d6","#8a4b00","you confirm")}{tile("12","Unsorted","#ececf1","#3c4043","no clear match")}{tile("9","Duplicates","#e8f0fd","#0a4fa8","skipped")}</div>'
  f'<div style="margin:16px 0 4px;font-size:11px;font-weight:600;color:{SUB};letter-spacing:.04em">FILED BY PROJECT</div>{prow("Northwind","112",100)}{prow("Contoso","64",57)}{prow("Internal","29",26)}'
  f'<div style="display:flex;gap:8px;margin-top:16px;align-items:center"><span style="color:{SUB};font-size:12px;flex:1">Copies are kept in each project’s Space. The originals stay in Outlook.</span>{btn("Undo import")}{btn("Review 31",True)}</div></div>')
dim = f'<div style="flex:1;background:#f7f7fa;position:relative;display:flex;align-items:center;justify-content:center"><div style="position:absolute;inset:0;background:rgba(0,0,0,.18)"></div><div style="position:relative">{sheet}</div></div>'
add("Email-import-summary.dc.html","Email import: summary",win(side3("Meetings")+dim),0,6360)

# review
def er(who, subj, proj, pct, why, sel=False, c=("#e3f4e8","#14612b")):
    bg = "#eaf1fc" if sel else "#fff"; bd = "#9bbbea" if sel else LINE
    return (f'<div style="display:flex;gap:10px;align-items:center;background:{bg};border:1px solid {bd};border-radius:10px;padding:9px 12px;margin-bottom:8px">{avatar(who)}<div style="flex:1;min-width:0"><div style="font-weight:500;white-space:nowrap;overflow:hidden;text-overflow:ellipsis">{subj}</div><div style="color:{SUB};font-size:12px">{who} · {why}</div></div>'
            f'<div style="text-align:right">{chip(proj, "#fff", INK)}<div style="margin-top:4px">{chip(f"{pct}% sure", *c)}</div></div></div>')
amb = ("#fff0d6","#8a4b00")
lst = (er("Priya","Re: Invoice template for March","Northwind",78,"thread matches",True,amb) + er("Dana","Test plan sign-off","Northwind",64,"also in Contoso meetings",False,amb) + er("Jordan","Rollback owner?","Contoso",71,"2 keywords",False,amb) + er("Sam","Offsite logistics","Internal",58,"sender is internal only",False,amb) + er("Marcus","Fwd: bridge details","Northwind",52,"thread, no keywords",False,amb) + er("Alex","Quick question","Unsure",21,"no signal",False,("#ececf1","#3c4043")))
def sig(ok, t, w):
    c = "#14612b" if ok else "#8a4b00"
    return f'<div style="display:flex;gap:8px;align-items:flex-start;padding:6px 0;border-top:1px solid #efeef3"><span style="color:{c};font-weight:600;width:14px">{"+" if ok else "−"}</span><div style="flex:1">{t}</div><span style="color:{SUB};font-size:12px">{w}</span></div>'
det = (card3("EMAIL", f'<div style="font-weight:600">Re: Invoice template for March</div><div style="color:{SUB};font-size:12px;margin:2px 0 8px">Priya · to you, Marcus · Mar 3</div><div style="line-height:1.45">Attached is the draft. Can we run it past Dana before the cutover runbook freeze on Thursday?</div>')
  + card3("WHY NORTHWIND", sig(True,"Priya is in 5 Northwind meetings","strong") + sig(True,"2 earlier emails in this thread are in Northwind","strong") + sig(True,"Mentions “cutover runbook”, a Northwind resource","medium") + sig(False,"Dana is also in Contoso meetings","weak"))
  + f'<div style="display:flex;align-items:center;gap:8px;margin-bottom:10px"><span style="width:16px;height:16px;border:1.5px solid #8a8a90;border-radius:4px;flex:none"></span><span>Always file mail from Priya under Northwind</span></div><div style="display:flex;gap:8px">{btn("Confirm Northwind",True)}{btn("Choose another")}</div>')
cR = topbar("Review","31 emails to confirm") + lst
add("Email-review.dc.html","Email import: review",shell3("Meetings",cR,det),1160,6360)

# duplicates
def dcase(n, title, how, res, rbg, rfg, detail):
    return (f'<div style="background:#fff;border:1px solid {LINE};border-radius:12px;padding:12px 14px;margin-bottom:12px"><div style="display:flex;align-items:center;gap:8px"><span style="width:22px;height:22px;border-radius:11px;background:#ececf1;display:flex;align-items:center;justify-content:center;font-weight:600;font-size:12px">{n}</span><b style="flex:1">{title}</b>{chip(res,rbg,rfg)}</div>'
            f'<div style="color:{SUB};font-size:12px;margin:6px 0 8px">{how}</div><div style="line-height:1.45">{detail}</div></div>')
cD = topbar("Dropping the same email twice","What happens, in three cases") + (
  dcase(1,"The exact same file again","Same Message-ID, which every email carries","Skipped","#e8f0fd","#0a4fa8","Nothing is added. A note appears: “Already filed in Northwind on Mar 4.” with Open and Add anyway.") +
  dcase(2,"The same email from another mailbox, or forwarded","Different Message-ID, but the sender, time, subject and body match","Looks like a copy","#fff0d6","#8a4b00","It is held for you with a side by side view. Keep one, keep both, or replace. Default is keep one.") +
  dcase(3,"A reply in the same thread","New Message-ID, quoted text from the earlier email","Filed as new","#e3f4e8","#14612b","It joins the thread under the same project. The quoted text is not counted again in summaries or search."))
pD = card3("HOW IT TELLS", kv((("Message-ID","exact match"),("Content fingerprint","sender, time, body"),("Thread headers","In-Reply-To"),("Attachments","same name and size")))) + card3("", f'<div style="line-height:1.45"><b>9 duplicates skipped</b> in the last import.<div style="color:{SUB};font-size:12px;margin-top:4px">Skipped emails are listed under Import history, so nothing disappears silently.</div></div>') + card3("", f'<div style="background:#fff0d6;border-radius:8px;padding:10px;line-height:1.4"><b>Looks like a copy</b><div style="font-size:12px;margin:4px 0 8px">“Fwd: bridge details” matches an email filed Mar 3.</div><div style="display:flex;gap:6px">{btn("Keep one")}{btn("Keep both")}</div></div>')
add("Email-duplicates.dc.html","Email import: duplicates",shell3("Meetings",cD,pD),2320,6360)

# ---------- round 5: email in daily use ----------
TABS5 = ["Overview","Decisions","Action Items","Meetings","Email","Resources","Tasks","Weekly Update"]
def head5(active, sub="12 meetings · 18 email threads · 4 people"):
    tabs = "".join(f'<button style="border:0;background:transparent;padding:10px 10px;font-size:13px;color:{ACC if t==active else SUB};font-weight:{600 if t==active else 400};border-bottom:2px solid {ACC if t==active else "transparent"}">{t}</button>' for t in TABS5)
    return f'<div style="padding:16px 22px 0;border-bottom:1px solid {LINE}"><div style="font-size:22px;font-weight:600">Northwind</div><div style="color:{SUB};margin:2px 0 8px">{sub}</div><div style="display:flex;gap:2px;margin-left:-10px">{tabs}</div></div>'
mailic = lambda c=SUB: ic("note", c)
def thread(who, subj, summ, chips, sel=False):
    bg = "#eaf1fc" if sel else "#fff"; bd = "#9bbbea" if sel else LINE
    return f'<div style="background:{bg};border:1px solid {bd};border-radius:10px;padding:9px 12px;margin-bottom:8px"><div style="display:flex;gap:8px;align-items:center"><b style="flex:1">{subj}</b><span style="color:{SUB};font-size:12px">{who}</span></div><div style="color:{SUB};font-size:12px;margin:3px 0 6px">{summ}</div><div style="display:flex;gap:6px;flex-wrap:wrap">{chips}</div></div>'
amberc = lambda t: chip(t,"#fff0d6","#8a4b00"); bluec = lambda t: chip(t,"#e8f0fd","#0a4fa8"); greenc = lambda t: chip(t,"#e3f4e8","#14612b")
th = (thread("Priya · Mar 3","Re: Invoice template for March","Draft attached. Wants Dana’s view before the runbook freeze.",greenc("Answers an item you were waiting on")+bluec("Linked: Contract review"),True)
    + thread("Dana · Mar 1","Test plan sign-off","Asks if the plan is final. No reply from you yet.",amberc("You owe a reply · 3 days")+bluec("Linked: Standup, Tue"))
    + thread("Marcus · Mar 1","Fwd: bridge details","Dial-in and code for Friday. Same as the snippet.",bluec("Linked: Standup, Tue")+chip("Duplicate of an email filed Mar 1"))
    + thread("Jordan · Feb 28","Cutover window options","Three options, Friday night preferred.",bluec("Decision found: Friday night"))
    + thread("Priya · Feb 26","Billing contacts","Priya, not Marcus, handles invoices.",chip("Added to Space notes")))
seg = f'<div style="display:flex;gap:8px;margin-bottom:12px;align-items:center">{pill("All 18")}{pill("Needs reply 2")}{pill("Waiting 3")}<span style="flex:1"></span>{btn("Drop emails here")}</div>'
dt = (card3("WHAT THIS THREAD ADDS", f'<div style="line-height:1.45">Priya sent the invoice template draft and asks that Dana review it before the cutover runbook freeze on Thursday.</div>')
  + card3("FOUND IN THIS EMAIL", f'<div style="display:flex;align-items:center;gap:8px;padding:4px 0"><span style="flex:1">Task: ask Dana to review the template</span>{btn("Add")}</div><div style="display:flex;align-items:center;gap:8px;padding:4px 0;border-top:1px solid #efeef3"><span style="flex:1">Closes: “Ask Priya for the template”</span>{btn("Mark done",True)}</div><div style="display:flex;align-items:center;gap:8px;padding:4px 0;border-top:1px solid #efeef3"><span style="flex:1">Deadline: Thursday, runbook freeze</span>{btn("Remind")}</div>')
  + f'<div style="display:flex;gap:8px">{btn("Draft reply",True)}{btn("Open in Outlook")}</div>')
b1 = win(side3("Northwind") + f'<div style="flex:1;min-width:0;display:flex;flex-direction:column;background:{BG3}">{head5("Email")}<div style="flex:1;display:flex;gap:16px;padding:14px 20px;min-height:0"><div style="flex:1;min-width:0">{seg}{th}</div><div style="width:290px;flex:none">{dt}</div></div></div>')
add("Day-project-email.dc.html","Project: Email tab",b1,0,7380)

# 2 brief
def bsec(t, rows): return f'<div style="margin-top:14px"><div style="font-size:11px;font-weight:600;color:{SUB};letter-spacing:.04em;margin-bottom:4px">{t}</div>{rows}</div>'
def brow(t, s="", tag=""): return f'<div style="display:flex;align-items:center;gap:8px;padding:6px 0;border-top:1px solid #efeef3"><div style="flex:1"><div style="font-weight:500">{t}</div><div style="color:{SUB};font-size:12px">{s}</div></div>{tag}</div>'
brief = (f'<div style="width:560px;background:#fff;border:1px solid {LINE};border-radius:14px;box-shadow:0 12px 40px rgba(0,0,0,.18);padding:18px 20px"><div style="display:flex;align-items:center;gap:8px"><b style="font-size:17px;flex:1">Northwind standup · in 10 minutes</b>{chip("Brief")}</div><div style="color:{SUB};margin-top:2px">Last met Tuesday · with Marcus, Priya, Dana</div>'
  + bsec("SINCE LAST TIME", brow("2 decisions, 1 question still open","Cutover Friday night · Who signs off?"))
  + bsec("FROM EMAIL, 4 NEW", brow("Priya sent the invoice template draft","Closes your waiting item",greenc("Mark done")) + brow("Dana asked about the test plan sign-off","You haven’t replied · 3 days",amberc("Reply owed")) + brow("Jordan listed three cutover windows","Friday night preferred",bluec("Decision?")))
  + bsec("OWED TO YOU", brow("Marcus: confirm the cutover window","3 days") + brow("Dana: sign off on the test plan","7 days"))
  + f'<div style="display:flex;gap:8px;margin-top:16px;justify-content:flex-end">{btn("Open Space")}{btn("Start recording",True)}</div></div>')
add("Day-brief.dc.html","Pre-meeting brief with email",win(side3("Today")+f'<div style="flex:1;background:{BG3};display:flex;align-items:center;justify-content:center">{brief}</div>'),1160,7380)

# 3 person profile
def tl(kind, t, s, d):
    k = "#0a64d6" if kind=="meeting" else "#8a4b00"
    lab_ = "Meeting" if kind=="meeting" else "Email"
    return f'<div style="display:flex;gap:10px;padding:8px 0;border-top:1px solid #efeef3"><span style="width:56px;color:{SUB};font-size:12px">{d}</span><div style="flex:1"><div style="display:flex;gap:8px;align-items:center"><span style="font-size:11px;font-weight:600;color:{k}">{lab_.upper()}</span><b>{t}</b></div><div style="color:{SUB};font-size:12px;margin-top:2px">{s}</div></div></div>'
prof_l = (f'<div style="display:flex;align-items:center;gap:14px;margin-bottom:14px">{avatar("Priya")}<div style="flex:1"><div style="font-size:22px;font-weight:600">Priya</div><div style="color:{SUB}">Billing · Northwind · priya@northwind.example</div></div>{btn("Draft email")}{btn("Add note")}</div>'
  + card3("CONTACT", f'<div style="display:flex;gap:18px"><div><div style="color:{SUB};font-size:12px">Last meeting</div><b>6 weeks ago</b></div><div><div style="color:{SUB};font-size:12px">Last email</div><b>2 days ago</b></div><div><div style="color:{SUB};font-size:12px">Usually</div><b>every 2 weeks</b></div><div style="flex:1;text-align:right">{greenc("Not going quiet")}</div></div>')
  + card3("TIMELINE", tl("email","Re: Invoice template for March","Sent the draft. Wants Dana’s view first.","Mar 3") + tl("email","Billing contacts","Priya handles invoices, not Marcus.","Feb 26") + tl("meeting","Contract review","Priya will own the invoice template.","Feb 24") + tl("email","Billing date","Asked to move invoicing to the 5th.","Feb 11")))
prof_r = (card3("PRIYA OWES YOU", f'<div style="line-height:1.4"><b>Invoice template</b><div style="color:{SUB};font-size:12px;margin:2px 0 6px">Asked Feb 24. Email arrived Mar 3.</div><div style="display:flex;gap:6px">{btn("Mark done",True)}{btn("Not yet")}</div></div>')
  + card3("YOU OWE PRIYA", f'<div style="line-height:1.4"><b>Reply about the billing date</b><div style="color:{SUB};font-size:12px;margin:2px 0 6px">Her Feb 11 email, no reply found.</div>{btn("Draft reply")}</div>')
  + card3("SHARED", kv((("Projects","Northwind"),("Meetings","5"),("Email threads","7"),("Topics","invoicing, billing")))))
add("Day-person.dc.html","Person profile with email",shell3("People",prof_l,prof_r),2320,7380)

# 4 notifications and reminders
def banner(title, body, a1, a2=""):
    b2 = f'<button style="border:1px solid {LINE};background:#fff;border-radius:6px;padding:4px 10px">{a2}</button>' if a2 else ""
    return (f'<div style="width:360px;background:rgba(255,255,255,.94);border-radius:14px;box-shadow:0 8px 24px rgba(0,0,0,.18);padding:12px 14px;margin-bottom:12px"><div style="display:flex;align-items:center;gap:8px;margin-bottom:4px"><span style="width:18px;height:18px;border-radius:5px;background:{ACC};display:flex;align-items:center;justify-content:center">{ic("mic","#fff",12)}</span><span style="font-size:12px;color:{SUB};flex:1">TeamsWatcher</span><span style="font-size:12px;color:{SUB}">now</span></div>'
            f'<div style="font-weight:600">{title}</div><div style="color:#3c4043;line-height:1.4;margin:2px 0 8px">{body}</div><div style="display:flex;gap:8px"><button style="border:0;background:{ACC};color:#fff;border-radius:6px;padding:4px 10px;font-weight:500">{a1}</button>{b2}</div></div>')
rem = (f'<div style="width:380px;background:#fff;border-radius:12px;box-shadow:0 12px 36px rgba(0,0,0,.22);overflow:hidden"><div style="padding:14px 16px;border-bottom:1px solid {LINE}"><div style="font-size:16px;font-weight:600;color:#d93025">Reminders</div><div style="color:{SUB};font-size:12px">TeamsWatcher: Northwind</div></div>'
  + "".join(f'<div style="display:flex;gap:10px;padding:10px 16px;border-top:1px solid #efeef3"><span style="width:16px;height:16px;border-radius:8px;border:1.5px solid #8a8a90;flex:none;margin-top:2px"></span><div style="flex:1"><div style="font-weight:500">{t}</div><div style="color:{SUB};font-size:12px;margin-top:2px">{s}</div></div></div>' for t,s in (("Reply to Dana: test plan sign-off","Thursday 9:00 · from an email, 3 days old"),("Ask Dana to review the invoice template","Thursday 9:00 · from Priya’s email, Mar 3"),("Check the runbook is frozen","Thursday 16:00 · from the Standup"),("Follow up with Marcus: bridge details","Friday 10:00 · from an email")))
  + f'<div style="padding:10px 16px;color:{SUB};font-size:12px;background:#fafafc">Only dated items go here. Undated ones stay in TeamsWatcher Tasks.</div></div>')
ban = banner("Priya replied: invoice template","This answers “Ask Priya for the template”. Mark it done?","Mark done","Open") + banner("Reply owed to Dana · 3 days","Test plan sign-off. Remind you Thursday morning?","Remind Thursday","Dismiss") + banner("Northwind standup in 10 minutes","4 new emails since last time. Brief is ready.","Open brief") + banner("Friday digest is ready","Includes 31 emails across 3 projects.","Open digest")
add("Day-notifications.dc.html","Notifications and Reminders",f'<div style="width:1080px;height:720px;box-sizing:border-box;border-radius:12px;overflow:hidden;background:linear-gradient(135deg,#c9d6ee,#e6dff0 60%,#f3e5e0);font-family:Inter,system-ui,sans-serif;color:{INK};font-size:13px;display:flex;padding:36px 44px;gap:44px;justify-content:space-between"><div style="padding-top:16px">{rem}</div><div>{ban}</div></div>',0,8220)

# 5 today
c5 = (topbar("Today","Tuesday · 3 meetings · 3 replies owed")
  + band("Needs your reply","3","from email","#fff6e3","#f0dcae","#8a4b00", trow("Dana: test plan sign-off", who("Dana")+age(3)+chip("email"), True, False) + trow("Priya: billing date", who("Priya")+age(24)+chip("email"), False, False) + trow("Jordan: cutover window options", who("Jordan")+age(9)+chip("email"), False, False), "Draft replies")
  + band("Waiting On","5","1 may be answered","#eaf1fc","#c6d9f6","#0a4fa8", trow("Priya: invoice template", who("Priya")+greenc("Email arrived Mar 3")+age(14), True, False) + trow("Marcus: confirm cutover window", who("Marcus")+age(3), False, False), "Nudge all")
  + band("Today’s meetings","3","","#eef0f4","#d6d9e0","#3c4043", trow("Northwind standup · 12:30", chip("Brief ready")+chip("4 new emails"), True, False) + trow("Contoso ops review · 14:00", chip("Brief ready")+chip("1 new email"), False, False)))
p5 = card3("", ring(60,"3 of 5 answered","Waiting items closed this month")) + card3("EMAIL TODAY", kv((("Filed","12"),("Needs review","3"),("Duplicates skipped","2")))) + cta("Review 3 emails")
add("Day-today.dc.html","Today with email",shell3("Today",c5,p5),1160,8220)

# 6 ask
ans = (f'<div style="width:640px;background:#fff;border-radius:14px;box-shadow:0 20px 60px rgba(0,0,0,.28);border:1px solid {LINE};overflow:hidden"><div style="display:flex;align-items:center;gap:10px;padding:14px 16px;border-bottom:1px solid {LINE}">{ic("search",SUB,18)}<span style="font-size:15px;flex:1">What did Priya say about the invoice template?</span>'
  f'<div style="display:flex;border:1px solid {LINE};border-radius:7px;overflow:hidden"><button style="border:0;background:{SEL};color:{ACC};padding:4px 10px;font-weight:500">Meetings + email</button><button style="border:0;background:#fff;color:{SUB};padding:4px 10px">Meetings only</button></div></div>'
  f'<div style="padding:16px 18px;line-height:1.55">Priya took ownership of the invoice template in the Feb 24 contract review. On Mar 3 she emailed a draft and asked that Dana review it before the cutover runbook freeze on Thursday. Nothing in the thread says it has been approved yet.'
  f'<div style="display:flex;gap:6px;flex-wrap:wrap;margin-top:12px">{bluec("Meeting · Contract review, Feb 24")}{chip("Email · Re: Invoice template, Mar 3","#fff0d6","#8a4b00")}{chip("Email · Billing contacts, Feb 26","#fff0d6","#8a4b00")}</div></div>'
  f'<div style="display:flex;gap:8px;padding:12px 16px;border-top:1px solid {LINE};background:#fafafc">{btn("Draft a reply to Priya",True)}{btn("Add task: review with Dana")}<span style="flex:1"></span><span style="color:{SUB};font-size:12px;align-self:center">Answered on this Mac</span></div></div>')
add("Day-ask.dc.html","Ask with email",win(side3("Today")+f'<div style="flex:1;background:{BG3};display:flex;align-items:center;justify-content:center">{ans}</div>'),2320,8220)

# ---------- round 6: commitments ----------
def side4(active, counts=None):
    counts = counts or {"Home":"","I Owe":18,"Waiting On":9,"Meetings":24,"People":31}
    def row(t, n="", sel=False, ind=False):
        bg = "#fff" if sel else "transparent"; col = ACC if sel else INK
        sh = "box-shadow:0 1px 3px rgba(0,0,0,.08);" if sel else ""
        return f'<div style="display:flex;align-items:center;padding:6px 10px;border-radius:8px;background:{bg};{sh}color:{col};font-weight:{500 if sel else 400};margin-left:{8 if ind else 0}px"><span style="flex:1">{t}</span><span style="color:{SUB};font-size:12px">{n}</span></div>'
    top = "".join(row(t, counts.get(t,""), t==active) for t in ("Home","I Owe","Waiting On","Meetings","People"))
    projs = "".join(row(t, n, t==active, True) for t,n in (("Northwind",7),("Atlas Migration",4),("Contoso",3),("Fabrikam",2),("Harbor Rebrand",1),("Internal",1)))
    s = f'<div style="display:flex;align-items:center;gap:8px;background:#fff;border:1px solid {LINE};border-radius:8px;padding:6px 10px;color:{SUB};margin-bottom:10px">{ic("search",SUB,14)}<span style="flex:1">Search</span><span style="font-size:12px">⌘K</span></div>'
    lb = f'<div style="font-size:11px;font-weight:600;color:{SUB};padding:14px 10px 4px;letter-spacing:.04em">PROJECTS</div>'
    ft = f'<div style="margin-top:auto;color:{SUB};font-size:11px;line-height:1.4;padding:8px 10px">Everything stays on this Mac. Last import 19:04.</div>'
    return f'<div style="width:210px;flex:none;background:{SIDE};border-right:1px solid {LINE};padding:12px 10px;box-sizing:border-box;display:flex;flex-direction:column;gap:2px">{s}{top}{lb}{projs}{ft}</div>'
def shell4(active, content, panel):
    return win(side4(active) + f'<div style="flex:1;min-width:0;background:{BG3};padding:18px 20px;box-sizing:border-box;display:flex;gap:16px"><div style="flex:1;min-width:0">{content}</div><div style="width:270px;flex:none">{panel}</div></div>')
redc = lambda t: chip(t,"#fde8e6","#a1261b"); ambc = lambda t: chip(t,"#fff0d6","#8a4b00"); grnc = lambda t: chip(t,"#e3f4e8","#14612b"); bluc = lambda t: chip(t,"#e8f0fd","#0a4fa8"); gryc = lambda t: chip(t,"#ececf1","#3c4043")

# 1 portfolio
def prow5(name, owe, od, wait, stale, nxt, st, first=False):
    bt = "" if first else f"border-top:1px solid #efeef3;"
    stc = {"At risk":redc,"On track":grnc,"Stalled":gryc}[st](st+" ▾")
    odt = redc(f"{od} overdue") if od else ""
    stt = ambc(f"{stale} stale") if stale else ""
    return (f'<div style="display:flex;align-items:center;gap:10px;padding:10px 0;{bt}"><b style="width:150px">{name}</b><div style="width:150px;display:flex;gap:6px;align-items:center"><span style="font-size:16px;font-weight:600;width:20px">{owe}</span>{odt}</div>'
            f'<div style="width:130px;display:flex;gap:6px;align-items:center"><span style="font-size:16px;font-weight:600;width:20px">{wait}</span>{stt}</div><span style="flex:1;color:{SUB}">{nxt}</span>{stc}</div>')
hd = f'<div style="display:flex;gap:10px;padding:2px 0 6px;color:{SUB};font-size:11px;font-weight:600;letter-spacing:.04em"><span style="width:150px">PROJECT</span><span style="width:150px">I OWE</span><span style="width:130px">WAITING ON</span><span style="flex:1">NEXT MEETING</span><span style="width:90px">YOUR STATUS</span></div>'
tbl = card3("", hd + prow5("Northwind",7,2,3,1,"Today 12:30","At risk",True) + prow5("Atlas Migration",4,1,1,0,"Friday","At risk") + prow5("Contoso",3,0,2,0,"Thursday","On track") + prow5("Fabrikam",2,0,0,0,"Next Tuesday","On track") + prow5("Harbor Rebrand",1,0,2,1,"Monday","On track") + prow5("Internal",1,0,1,0,"None scheduled","Stalled"))
c6 = topbar("Home","6 projects · 18 things you owe · 9 waiting on others") + f'<div style="display:flex;gap:8px;margin-bottom:12px">{pill("Most overdue first")}{pill("All projects")}</div>' + tbl
def dl(t, s, p): return f'<div style="padding:7px 0;border-top:1px solid #efeef3"><div style="font-weight:500">{t}</div><div style="color:{SUB};font-size:12px;margin-top:2px">{p} · {s}</div></div>'
p6 = card3("DUE OR OVERDUE TODAY · 5", dl("Send the revised SOW","Overdue 3 days","Northwind") + dl("Reply to Dana: test plan","Due today","Northwind") + dl("Share the cutover plan","Overdue 1 day","Atlas") + f'<div style="color:{ACC};font-weight:500;padding-top:8px">2 more</div>') + card3("", f'<div style="line-height:1.45"><b>Priya’s email may close an item</b><div style="color:{SUB};font-size:12px;margin:2px 0 6px">Invoice template, Northwind</div>{btn("Review",True)}</div>') + cta("Open I Owe")
add("Commit-home.dc.html","Home: all projects at a glance",shell4("Home",c6,p6),0,9240)

# 2 I owe list
def src_(k): return {"Call":bluc("Call · Standup, Tue"),"Email":ambc("Email · Dana"),"Typed":gryc("Typed")}[k] if "·" not in k else bluc(k)
def irow(t, chips, first=False, done=False):
    bt = "" if first else "border-top:1px solid #efeef3;"
    box = '<span style="width:16px;height:16px;border-radius:8px;border:1.5px solid #8a8a90;flex:none"></span>'
    return f'<div style="display:flex;align-items:center;gap:10px;padding:9px 0;{bt}">{box}<div style="flex:1;min-width:0"><div style="font-weight:500">{t}</div><div style="display:flex;gap:6px;margin-top:4px;flex-wrap:wrap">{chips}</div></div></div>'
rem_ = chip("In Reminders","#fff","#3c4043")
nb = irow("Send the revised statement of work", redc("Overdue 3 days")+bluc("Call · Review, Mar 3")+rem_, True) + irow("Reply to Dana: test plan sign-off", ambc("Due today")+ambc("Email · Dana, Mar 1")+rem_) + irow("Confirm the cutover window with Marcus", gryc("No date")+bluc("Call · Standup, Tue"))
at = irow("Share the cutover plan with the vendor", redc("Overdue 1 day")+bluc("Call · Atlas sync, Mon"), True) + irow("Book the data migration rehearsal", ambc("Due Thursday")+gryc("Typed"))
co = irow("Name an owner for the rollback runbook", gryc("No date")+bluc("Call · Ops review, Thu"), True)
seg6 = f'<div style="display:flex;gap:8px;align-items:center;margin-bottom:12px"><div style="display:flex;border:1px solid {LINE};border-radius:16px;overflow:hidden"><button style="border:0;background:{SEL};color:{ACC};padding:5px 14px;font-weight:500">I owe 18</button><button style="border:0;background:#fff;color:{SUB};padding:5px 14px">Owed to me 9</button></div>{pill("All projects")}<span style="flex:1"></span>{btn("Add item",True)}</div>'
c7 = topbar("I owe","Across 6 projects · 3 overdue") + seg6 + band("Northwind","7","3 shown","#fdeeed","#f4c9c5","#a1261b",nb,"Show all") + band("Atlas Migration","4","2 shown","#fff6e3","#f0dcae","#8a4b00",at,"Show all") + band("Contoso","3","1 shown","#eef0f4","#d6d9e0","#3c4043",co,"Show all")
p7 = card3("", ring(75,"6 of 8 done","Closed this week")) + card3("WHERE ITEMS COME FROM", kv((("Calls","9"),("Email","5"),("Typed","4")))) + card3("", f'<div style="color:{SUB};line-height:1.45">Dated items also appear in Reminders. Undated ones stay here.</div>') + cta("Add item  ⌃⌥T")
add("Commit-i-owe.dc.html","I owe: everything, by project",shell4("I Owe",c7,p7),1160,9240)

# 3 item detail
def sc(t, body, extra=""): return card3(t, f'<div style="line-height:1.5">{body}</div>{extra}')
c8 = (f'<div style="display:flex;align-items:center;gap:10px;margin-bottom:6px"><span style="width:20px;height:20px;border-radius:10px;border:1.5px solid #8a8a90"></span><div style="font-size:20px;font-weight:600">Reply to Dana: test plan sign-off</div></div><div style="display:flex;gap:6px;margin:0 0 14px 30px">{chip("Northwind")}{ambc("Due today")}{ambc("Email · Dana, Mar 1")}</div>'
  + sc("WHERE IT CAME FROM", f'<div style="border-left:3px solid #c6d9f6;padding-left:10px;color:#3c4043">“Is the test plan final? I need your sign-off before we lock the runbook.”<div style="color:{SUB};font-size:12px;margin-top:4px">Dana · Mar 1, 09:14 · Test plan sign-off</div></div><div style="margin-top:10px">Also raised in <b>Standup, Tue</b> at 12:40: “Dana is waiting on the test plan.”</div>')
  + card3("LOOKS DONE?", f'<div style="background:#e3f4e8;border-radius:8px;padding:10px;line-height:1.45"><b>You replied to Dana today at 08:47.</b><div style="color:#14612b;font-size:12px;margin:2px 0 8px">“Plan is final, signing off now.”</div><div style="display:flex;gap:8px">{btn("Mark done",True)}{btn("Not yet")}</div></div>'))
p8 = card3("ACTIONS", "".join(f'<div style="padding:8px 0;border-top:1px solid #efeef3;font-weight:500">{t}</div>' for t in ("Done","Snooze to tomorrow","Move to another project","Send to Reminders: Thu 9:00","Not a commitment"))) + card3("", f'<div style="color:{SUB};font-size:12px;line-height:1.45">“Not a commitment” hides it and teaches the app to skip similar lines.</div>')
add("Commit-detail.dc.html","One item: why it’s here",shell4("I Owe",c8,p8),2320,9240)

# 4 quick add
chipbtn = lambda t: f'<span style="border:1px solid {LINE};background:#fff;border-radius:14px;padding:4px 10px;font-weight:500">{t}</span>'
qa = (f'<div style="width:600px;background:rgba(255,255,255,.96);border-radius:16px;box-shadow:0 20px 60px rgba(0,0,0,.3);border:1px solid {LINE};overflow:hidden"><div style="display:flex;align-items:center;gap:10px;padding:16px 18px;border-bottom:1px solid {LINE}"><span style="width:18px;height:18px;border-radius:9px;border:1.5px solid #8a8a90"></span><span style="font-size:17px;flex:1">send Dana the SOW by Friday</span><span style="color:{SUB};font-size:12px">⌃⌥T</span></div>'
  f'<div style="display:flex;gap:8px;align-items:center;padding:12px 18px;flex-wrap:wrap">{chipbtn("I owe")}{chipbtn("Northwind")}{chipbtn("Due Friday")}<span style="color:{SUB};font-size:12px;flex:1">Project guessed from Dana</span></div>'
  f'<div style="display:flex;align-items:center;gap:10px;padding:0 18px 14px"><span style="width:34px;height:20px;border-radius:10px;background:{ACC};position:relative;flex:none"><span style="position:absolute;top:2px;right:2px;width:16px;height:16px;border-radius:8px;background:#fff"></span></span><span>Also add to Reminders</span><span style="flex:1"></span>{btn("Add",True)}</div>'
  f'<div style="background:#fafafc;border-top:1px solid {LINE};padding:10px 18px"><div style="font-size:11px;font-weight:600;color:{SUB};letter-spacing:.04em;margin-bottom:4px">FROM YOUR LATEST EMAIL AND CALLS</div>'
  + "".join(f'<div style="display:flex;align-items:center;gap:8px;padding:5px 0"><span style="flex:1">{t}</span>{btn("Add")}</div>' for t in ("Ask Dana to review the invoice template","Reply to Jordan: storage options","Send the dial-in to the vendor"))
  + '</div></div>')
add("Commit-quick-add.dc.html","Quick add from anywhere",f'<div style="width:1080px;height:720px;box-sizing:border-box;border-radius:12px;overflow:hidden;background:linear-gradient(135deg,#c9d6ee,#e6dff0 60%,#f3e5e0);font-family:Inter,system-ui,sans-serif;color:{INK};font-size:13px;display:flex;justify-content:center;padding-top:150px">{qa}</div>',0,10080)

# ---------- round 7: punching up the design language ----------
def winx(inner, bar="#ececf1", barfg=SUB, bg="#fff", border="#c9c8ce", fg=INK, w=1080, h=720):
    dots = "".join(f'<span style="width:12px;height:12px;border-radius:6px;background:{c}"></span>' for c in ("#ff5f57","#febc2e","#28c840"))
    return f'<div style="width:{w}px;height:{h}px;box-sizing:border-box;border-radius:12px;overflow:hidden;border:1px solid {border};background:{bg};font-family:Inter,system-ui,sans-serif;color:{fg};font-size:13px;display:flex;flex-direction:column"><div style="height:38px;background:{bar};display:flex;align-items:center;gap:8px;padding:0 14px;flex:none">{dots}<span style="margin-left:14px;font-weight:600;color:{barfg}">TeamsWatcher</span></div><div style="flex:1;display:flex;min-height:0">{inner}</div></div>'
PROJ = [("Northwind",7,2,3,1,"Today 12:30","At risk","#1f4fd8"),("Atlas Migration",4,1,1,0,"Friday","At risk","#c2410c"),("Contoso",3,0,2,0,"Thursday","On track","#0f6b3a"),("Fabrikam",2,0,0,0,"Next Tuesday","On track","#6b2fc4"),("Harbor Rebrand",1,0,2,1,"Monday","On track","#0b6e74"),("Internal",1,0,1,0,"None scheduled","Stalled","#4b5563")]

# A: editorial
SER = "font-family:Instrument Serif,Georgia,serif;"
MONO = "font-family:JetBrains Mono,ui-monospace,Menlo,monospace;"
rowsA = ""
for i,(n,o,od,w,st,nx,s,c) in enumerate(PROJ):
    bt = "border-top:2px solid #1b1a17;" if i==0 else "border-top:1px solid #d9d3c7;"
    odt = f'<span style="color:#b8361a;font-weight:600">{od} overdue</span>' if od else '<span style="color:#6b655a">none overdue</span>'
    sc_ = {"At risk":"#b8361a","On track":"#2f6b3c","Stalled":"#6b655a"}[s]
    rowsA += (f'<div style="display:flex;align-items:baseline;gap:16px;padding:10px 0;{bt}"><span style="{SER}font-size:28px;width:270px;color:#1b1a17">{n}</span>'
              f'<span style="{MONO}width:90px;font-size:14px"><b style="font-size:20px">{o}</b> owed</span><span style="width:120px;font-size:13px">{odt}</span><span style="{MONO}width:110px;font-size:13px;color:#4d483f">{w} waiting</span>'
              f'<span style="flex:1;color:#4d483f;font-size:13px">{nx}</span><span style="font-size:11px;letter-spacing:.12em;font-weight:700;color:{sc_}">{s.upper()} ▾</span></div>')
mainA = (f'<div style="flex:1;background:#faf7f2;padding:30px 44px;box-sizing:border-box;overflow:hidden"><div style="font-size:12px;letter-spacing:.14em;color:#5b564c;font-weight:600">TUESDAY, MARCH 4</div>'
  f'<div style="{SER}font-size:56px;line-height:1.02;margin:10px 0 12px;color:#1b1a17">You owe <span style="color:#c8401d">18 things</span><br>across 6 projects.</div>'
  f'<div style="color:#4d483f;font-size:15px;margin-bottom:22px">3 are overdue. Dana has waited longest, 7 days. <span style="color:#c8401d;font-weight:600">Start with the SOW.</span></div>{rowsA}</div>')
add("Punch-editorial.dc.html","Direction A: editorial",winx(side4("Home")+mainA,bar="#efe9de"),0,11120)

# B: command center (dark)
D_BG,D_PANEL,D_LINE,D_INK,D_SUB,D_ACC,D_WARN = "#0d0f13","#161a21","#272c37","#e8eaf0","#a3acbb","#5eead4","#ff8a5b"
def spark(pts, color):
    mx = max(pts); n = len(pts)
    xy = " ".join(f"{round(i*(100/(n-1)))},{round(30-p/mx*26)}" for i,p in enumerate(pts))
    return f'<svg aria-hidden="true" width="100" height="32" viewBox="0 0 100 32"><polyline points="{xy}" fill="none" stroke="{color}" stroke-width="2" stroke-linejoin="round" stroke-linecap="round"/></svg>'
def dtile(lbl, num, sub, pts, color):
    return f'<div style="flex:1;background:{D_PANEL};border:1px solid {D_LINE};border-radius:12px;padding:12px 14px"><div style="color:{D_SUB};font-size:11px;font-weight:600;letter-spacing:.08em">{lbl}</div><div style="display:flex;align-items:flex-end;justify-content:space-between;margin-top:6px"><div style="{MONO}font-size:34px;font-weight:500;color:{color}">{num}</div>{spark(pts,color)}</div><div style="color:{D_SUB};font-size:12px;margin-top:4px">{sub}</div></div>'
tiles = dtile("I OWE","18","up 3 since Monday",[9,11,12,14,15,18],D_ACC)+dtile("OVERDUE","3","1 more by tomorrow",[1,1,2,2,3,3],D_WARN)+dtile("WAITING ON","9","2 may be answered",[8,8,9,9,9,9],"#a5b4fc")+dtile("MEETINGS TODAY","3","next at 12:30",[2,3,3,2,4,3],"#fcd34d")
def dbar(n,o,w,c):
    return (f'<div style="display:flex;align-items:center;gap:12px;padding:9px 0;border-top:1px solid {D_LINE}"><span style="width:130px;font-weight:500">{n}</span><div style="flex:1;display:flex;gap:3px;height:10px"><div style="width:{o*11}px;background:{c};border-radius:3px"></div><div style="width:{w*11}px;background:{c};opacity:.35;border-radius:3px"></div></div>'
            f'<span style="{MONO}width:84px;text-align:right;color:{D_SUB};font-size:12px">{o} owed · {w} wait</span></div>')
pan1 = f'<div style="flex:1.4;background:{D_PANEL};border:1px solid {D_LINE};border-radius:12px;padding:12px 16px"><div style="color:{D_SUB};font-size:11px;font-weight:600;letter-spacing:.08em;margin-bottom:4px">PROJECTS · SOLID = I OWE, FADED = WAITING ON</div>' + "".join(dbar(p[0],p[1],p[3],p[7] if p[7] not in ("#4b5563","#0f6b3a") else {"#4b5563":"#94a3b8","#0f6b3a":"#4ade80"}[p[7]]) for p in PROJ) + '</div>'
heat = "".join(f'<div style="flex:1;height:34px;border-radius:6px;background:{D_ACC};opacity:{o}"></div>' for o in (.25,.5,.9,1,.6,.2,.15))
nxt = "".join(f'<div style="padding:8px 0;border-top:1px solid {D_LINE}"><div style="font-weight:500">{t}</div><div style="color:{D_SUB};font-size:12px;margin-top:2px">{s}</div></div>' for t,s in (("Send the revised SOW","Northwind · overdue 3 days"),("Reply to Dana","Northwind · due today"),("Share the cutover plan","Atlas · overdue 1 day")))
pan2 = f'<div style="flex:1;background:{D_PANEL};border:1px solid {D_LINE};border-radius:12px;padding:12px 16px"><div style="color:{D_SUB};font-size:11px;font-weight:600;letter-spacing:.08em;margin-bottom:8px">DUE THIS WEEK</div><div style="display:flex;gap:6px">{heat}</div><div style="display:flex;gap:6px;color:{D_SUB};font-size:11px;margin:4px 0 12px"><span style="flex:1;text-align:center">M</span><span style="flex:1;text-align:center">T</span><span style="flex:1;text-align:center">W</span><span style="flex:1;text-align:center">T</span><span style="flex:1;text-align:center">F</span><span style="flex:1;text-align:center">S</span><span style="flex:1;text-align:center">S</span></div><div style="color:{D_SUB};font-size:11px;font-weight:600;letter-spacing:.08em;margin-bottom:2px">DO NEXT</div>{nxt}</div>'
dside = f'<div style="width:200px;flex:none;background:#10131a;border-right:1px solid {D_LINE};padding:14px 10px;box-sizing:border-box;display:flex;flex-direction:column;gap:2px;color:{D_INK}">' + "".join(f'<div style="padding:7px 10px;border-radius:8px;background:{"#1f2530" if t=="Home" else "transparent"};color:{D_ACC if t=="Home" else D_INK};font-weight:{600 if t=="Home" else 400};display:flex"><span style="flex:1">{t}</span><span style="color:{D_SUB}">{n}</span></div>' for t,n in (("Home",""),("I Owe","18"),("Waiting On","9"),("Meetings","24"),("People","31"))) + f'<div style="margin-top:auto;color:{D_SUB};font-size:11px;padding:8px 10px;line-height:1.4">Everything stays on this Mac.</div></div>'
mainB = f'<div style="flex:1;min-width:0;background:{D_BG};padding:20px 22px;box-sizing:border-box;color:{D_INK}"><div style="display:flex;align-items:baseline;gap:12px;margin-bottom:14px"><span style="font-size:24px;font-weight:600">Home</span><span style="color:{D_SUB}">Tuesday, March 4 · 6 projects</span></div><div style="display:flex;gap:12px;margin-bottom:12px">{tiles}</div><div style="display:flex;gap:12px">{pan1}{pan2}</div></div>'
add("Punch-dark.dc.html","Direction B: command center",winx(dside+mainB,bar="#10131a",barfg=D_SUB,bg=D_BG,border="#272c37"),1160,11120)

# C: colour-coded tiles
def ptile(n,o,od,w,st,nx,s,c):
    odp = f'<span style="background:rgba(255,255,255,.22);border-radius:12px;padding:3px 10px;font-weight:600">{od} overdue</span>' if od else f'<span style="background:rgba(255,255,255,.14);border-radius:12px;padding:3px 10px">on time</span>'
    return (f'<div style="background:{c};color:#fff;border-radius:18px;padding:16px 18px;display:flex;flex-direction:column;gap:6px;box-sizing:border-box;height:200px"><div style="display:flex;align-items:center"><b style="font-size:16px;flex:1">{n}</b><span style="font-size:11px;font-weight:700;letter-spacing:.08em">{s.upper()} ▾</span></div>'
            f'<div style="display:flex;align-items:baseline;gap:8px;margin-top:4px"><span style="font-size:60px;font-weight:600;line-height:1">{o}</span><span style="font-size:14px">I owe</span></div>'
            f'<div style="display:flex;gap:6px;align-items:center">{odp}<span style="font-size:12px">{w} waiting on others</span></div><div style="margin-top:auto;font-size:12px;border-top:1px solid rgba(255,255,255,.3);padding-top:8px">Next meeting: {nx}</div></div>')
grid = "".join(ptile(*p) for p in PROJ)
mainC = (f'<div style="flex:1;min-width:0;background:#fff;padding:22px 26px;box-sizing:border-box"><div style="display:flex;align-items:flex-end;gap:12px;margin-bottom:16px"><div style="flex:1"><div style="font-size:30px;font-weight:700;letter-spacing:-.02em">Home</div><div style="color:{SUB};margin-top:2px">18 things you owe · 9 waiting on others</div></div>{pill("Most overdue first")}{btn("Add item",True)}</div>'
  f'<div style="display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:14px">{grid}</div></div>')
add("Punch-colour.dc.html","Direction C: colour-coded projects",winx(side4("Home")+mainC),2320,11120)

# ---------- round 8: Direction B in depth (dark and light) ----------
TH = {
 "dark": dict(name="Dark", bg="#0d0f13", panel="#161a21", line="#272c37", ink="#e8eaf0", sub="#a3acbb", acc="#5eead4", warn="#ff8a5b", ind="#a5b4fc", amb="#fcd34d", side="#10131a", sel="#1f2530", bar="#10131a", border="#272c37", btn="#232936", btnfg="#e8eaf0", onacc="#06201c",
   chip=dict(n=("#232936","#cbd2de"),w=("#3a2218","#ff8a5b"),o=("#12342b","#5eead4"),i=("#232a4a","#a5b4fc"),a=("#3a3018","#fcd34d")),
   proj=["#60a5fa","#fb923c","#4ade80","#c084fc","#2dd4bf","#94a3b8"]),
 "light": dict(name="Light", bg="#f3f4f7", panel="#ffffff", line="#e0e3ea", ink="#14171c", sub="#566070", acc="#0f766e", warn="#c2410c", ind="#4f46e5", amb="#a16207", side="#eceef3", sel="#ffffff", bar="#e6e8ee", border="#c9ccd4", btn="#ffffff", btnfg="#14171c", onacc="#ffffff",
   chip=dict(n=("#e8eaf0","#3a4352"),w=("#fde8dd","#9a3412"),o=("#d8f3ee","#0f5f58"),i=("#e5e7ff","#3730a3"),a=("#fdf0cc","#854d0e")),
   proj=["#1d4ed8","#c2410c","#15803d","#7e22ce","#0f766e","#475569"]),
}
PN = ["Northwind","Atlas Migration","Contoso","Fabrikam","Harbor Rebrand","Internal"]
def cT(T,t,k="n"):
    bg,fg = T["chip"][k]
    return f'<span style="font-size:11px;font-weight:600;background:{bg};color:{fg};border-radius:6px;padding:2px 7px;white-space:nowrap">{t}</span>'
def panelT(T,label,inner,flex="",pad="12px 16px"):
    h = f'<div style="color:{T["sub"]};font-size:11px;font-weight:600;letter-spacing:.08em;margin-bottom:8px">{label}</div>' if label else ""
    return f'<div style="{flex}background:{T["panel"]};border:1px solid {T["line"]};border-radius:12px;padding:{pad};box-sizing:border-box">{h}{inner}</div>'
def btnT(T,t,primary=False):
    if primary: return f'<button style="border:0;background:{T["acc"]};color:{T["onacc"]};border-radius:8px;padding:6px 14px;font-weight:600">{t}</button>'
    return f'<button style="border:1px solid {T["line"]};background:{T["btn"]};color:{T["btnfg"]};border-radius:8px;padding:5px 12px;font-weight:500">{t}</button>'
def sparkT(pts,color,w=100):
    mx=max(pts); n=len(pts)
    xy=" ".join(f"{round(i*(w/(n-1)))},{round(30-p/mx*26)}" for i,p in enumerate(pts))
    return f'<svg aria-hidden="true" width="{w}" height="32" viewBox="0 0 {w} 32"><polyline points="{xy}" fill="none" stroke="{color}" stroke-width="2" stroke-linejoin="round" stroke-linecap="round"/></svg>'
def tileT(T,lbl,num,sub,pts,color):
    return f'<div style="flex:1;background:{T["panel"]};border:1px solid {T["line"]};border-radius:12px;padding:12px 14px"><div style="color:{T["sub"]};font-size:11px;font-weight:600;letter-spacing:.08em">{lbl}</div><div style="display:flex;align-items:flex-end;justify-content:space-between;margin-top:6px"><div style="{MONO}font-size:34px;font-weight:500;color:{color}">{num}</div>{sparkT(pts,color)}</div><div style="color:{T["sub"]};font-size:12px;margin-top:4px">{sub}</div></div>'
def sideT(T,active,counts=None):
    counts=counts or {"I Owe":"18","Waiting On":"9","Meetings":"24","People":"31"}
    nav="".join(f'<div style="padding:7px 10px;border-radius:8px;background:{T["sel"] if t==active else "transparent"};{"box-shadow:0 1px 3px rgba(0,0,0,.08);" if (t==active and T["name"]=="Light") else ""}color:{T["acc"] if t==active else T["ink"]};font-weight:{600 if t==active else 400};display:flex"><span style="flex:1">{t}</span><span style="color:{T["sub"]}">{counts.get(t,"")}</span></div>' for t in ("Home","I Owe","Waiting On","Meetings","People"))
    nums=(7,4,3,2,1,1)
    pr="".join(f'<div style="padding:6px 10px;border-radius:8px;background:{T["sel"] if n==active else "transparent"};{"box-shadow:0 1px 3px rgba(0,0,0,.08);" if (n==active and T["name"]=="Light") else ""}display:flex;align-items:center;gap:8px;color:{T["ink"]}"><span style="width:8px;height:8px;border-radius:4px;background:{T["proj"][i]}"></span><span style="flex:1">{n}</span><span style="color:{T["sub"]};font-size:12px">{nums[i]}</span></div>' for i,n in enumerate(PN))
    lb=f'<div style="font-size:11px;font-weight:600;color:{T["sub"]};padding:14px 10px 4px;letter-spacing:.08em">PROJECTS</div>'
    s=f'<div style="display:flex;align-items:center;gap:8px;background:{T["panel"]};border:1px solid {T["line"]};border-radius:8px;padding:6px 10px;color:{T["sub"]};margin-bottom:10px">{ic("search",T["sub"],14)}<span style="flex:1">Search</span><span style="{MONO}font-size:11px">⌘K</span></div>'
    return f'<div style="width:210px;flex:none;background:{T["side"]};border-right:1px solid {T["line"]};padding:14px 10px;box-sizing:border-box;display:flex;flex-direction:column;gap:2px;color:{T["ink"]}">{s}{nav}{lb}{pr}<div style="margin-top:auto;color:{T["sub"]};font-size:11px;padding:8px 10px;line-height:1.4">Everything stays on this Mac.</div></div>'
def winT(T,inner): return winx(inner,bar=T["bar"],barfg=T["sub"],bg=T["bg"],border=T["border"],fg=T["ink"])
def mainT(T,inner): return f'<div style="flex:1;min-width:0;background:{T["bg"]};padding:20px 22px;box-sizing:border-box;color:{T["ink"]}">{inner}</div>'
def titleT(T,t,sub,right=""): return f'<div style="display:flex;align-items:center;gap:12px;margin-bottom:14px"><span style="font-size:24px;font-weight:600">{t}</span><span style="color:{T["sub"]};flex:1">{sub}</span>{right}</div>'

def homeT(T):
    tiles=tileT(T,"I OWE","18","up 3 since Monday",[9,11,12,14,15,18],T["acc"])+tileT(T,"OVERDUE","3","1 more by tomorrow",[1,1,2,2,3,3],T["warn"])+tileT(T,"WAITING ON","9","2 may be answered",[8,8,9,9,9,9],T["ind"])+tileT(T,"MEETINGS TODAY","3","next at 12:30",[2,3,3,2,4,3],T["amb"])
    data=[(7,3),(4,1),(3,2),(2,0),(1,2),(1,1)]
    rows="".join(f'<div style="display:flex;align-items:center;gap:12px;padding:9px 0;border-top:1px solid {T["line"]}"><span style="width:8px;height:8px;border-radius:4px;background:{T["proj"][i]}"></span><span style="width:120px;font-weight:500">{PN[i]}</span><div style="flex:1;display:flex;gap:3px;height:10px"><div style="width:{o*11}px;background:{T["proj"][i]};border-radius:3px"></div><div style="width:{w*11}px;background:{T["proj"][i]};opacity:.35;border-radius:3px"></div></div><span style="{MONO}width:96px;text-align:right;color:{T["sub"]};font-size:12px">{o} owed · {w} wait</span></div>' for i,(o,w) in enumerate(data))
    p1=panelT(T,"PROJECTS · SOLID = I OWE, FADED = WAITING ON",rows,"flex:1.4;")
    heat="".join(f'<div style="flex:1;height:34px;border-radius:6px;background:{T["acc"]};opacity:{o}"></div>' for o in (.25,.5,.9,1,.6,.2,.15))
    days="".join(f'<span style="flex:1;text-align:center">{d}</span>' for d in "MTWTFSS")
    nxt="".join(f'<div style="padding:8px 0;border-top:1px solid {T["line"]}"><div style="font-weight:500">{t}</div><div style="color:{T["sub"]};font-size:12px;margin-top:2px">{s}</div></div>' for t,s in (("Send the revised SOW","Northwind · overdue 3 days"),("Reply to Dana","Northwind · due today"),("Share the cutover plan","Atlas · overdue 1 day")))
    p2=panelT(T,"DUE THIS WEEK",f'<div style="display:flex;gap:6px">{heat}</div><div style="display:flex;gap:6px;color:{T["sub"]};font-size:11px;margin:4px 0 12px">{days}</div><div style="color:{T["sub"]};font-size:11px;font-weight:600;letter-spacing:.08em;margin-bottom:2px">DO NEXT</div>{nxt}',"flex:1;")
    return titleT(T,"Home","Tuesday, March 4 · 6 projects")+f'<div style="display:flex;gap:12px;margin-bottom:12px">{tiles}</div><div style="display:flex;gap:12px">{p1}{p2}</div>'

def oweT(T):
    def row(t,chips,due,dc,first=False):
        bt="" if first else f"border-top:1px solid {T['line']};"
        return f'<div style="display:flex;align-items:center;gap:10px;padding:8px 0;{bt}"><span style="width:16px;height:16px;border-radius:5px;border:1.5px solid {T["sub"]};flex:none"></span><div style="flex:1;min-width:0"><div style="font-weight:500">{t}</div><div style="display:flex;gap:6px;margin-top:4px">{chips}</div></div><span style="{MONO}font-size:12px;color:{dc}">{due}</span></div>'
    def grp(i,n,cnt,rows):
        return panelT(T,"",f'<div style="display:flex;align-items:center;gap:8px;margin-bottom:4px"><span style="width:10px;height:10px;border-radius:5px;background:{T["proj"][i]}"></span><b style="flex:1">{n}</b><span style="{MONO}color:{T["sub"]};font-size:12px">{cnt}</span></div>{rows}',"margin-bottom:12px;","10px 16px")
    call=cT(T,"Call","i"); em=cT(T,"Email","a"); ty=cT(T,"Typed"); rm=cT(T,"In Reminders")
    g1=grp(0,"Northwind","7 · showing 3",row("Send the revised statement of work",call+rm,"3d overdue",T["warn"],True)+row("Reply to Dana: test plan sign-off",em+rm,"today",T["amb"])+row("Confirm the cutover window with Marcus",call,"no date",T["sub"]))
    g2=grp(1,"Atlas Migration","4 · showing 3",row("Share the cutover plan with the vendor",call,"1d overdue",T["warn"],True)+row("Book the data migration rehearsal",ty,"Thu",T["amb"])+row("Reply to Jordan: storage options",em,"no date",T["sub"]))
    g3=grp(2,"Contoso","3 · showing 2",row("Name an owner for the rollback runbook",call,"no date",T["sub"],True)+row("Send meeting notes to Sam",ty,"no date",T["sub"]))
    seg=f'<div style="display:flex;border:1px solid {T["line"]};border-radius:8px;overflow:hidden"><button style="border:0;background:{T["sel"] if T["name"]=="Dark" else T["acc"]};color:{T["acc"] if T["name"]=="Dark" else T["onacc"]};padding:5px 14px;font-weight:600">I owe 18</button><button style="border:0;background:{T["panel"]};color:{T["sub"]};padding:5px 14px">Owed to me 9</button></div>'
    top=titleT(T,"I owe","across 6 projects",seg+btnT(T,"Add item  ⌃⌥T",True))
    rail=(tileT(T,"OVERDUE","3","oldest: 3 days",[1,1,2,2,3,3],T["warn"]).replace("flex:1;","")+'<div style="height:12px"></div>'+tileT(T,"DONE THIS WEEK","6","of 8 due",[1,2,2,4,5,6],T["acc"]).replace("flex:1;","")+'<div style="height:12px"></div>'
          +panelT(T,"WHERE ITEMS COME FROM",f'<div style="display:flex;justify-content:space-between;padding:3px 0"><span>Calls</span><span style="{MONO}">9</span></div><div style="display:flex;justify-content:space-between;padding:3px 0"><span>Email</span><span style="{MONO}">5</span></div><div style="display:flex;justify-content:space-between;padding:3px 0"><span>Typed</span><span style="{MONO}">4</span></div>'))
    return top+f'<div style="display:flex;gap:16px"><div style="flex:1;min-width:0">{g1}{g2}{g3}</div><div style="width:230px;flex:none">{rail}</div></div>'

def projT(T):
    tabs="".join(f'<span style="padding:8px 2px;margin-right:18px;color:{T["acc"] if t=="Overview" else T["sub"]};font-weight:{600 if t=="Overview" else 400};border-bottom:2px solid {T["acc"] if t=="Overview" else "transparent"}">{t}</span>' for t in ("Overview","Commitments","Meetings","Decisions","Plan","Update","Email"))
    hdr=f'<div style="display:flex;align-items:center;gap:10px;margin-bottom:4px"><span style="width:12px;height:12px;border-radius:6px;background:{T["proj"][0]}"></span><span style="font-size:24px;font-weight:600">Northwind</span>{cT(T,"AT RISK ▾","w")}<span style="color:{T["sub"]};font-size:12px">set by you</span><span style="flex:1"></span>{btnT(T,"Brief")}{btnT(T,"Add item",True)}</div><div style="color:{T["sub"]};margin-bottom:10px">12 meetings · 18 email threads · 4 people · next meeting today 12:30</div><div style="display:flex;border-bottom:1px solid {T["line"]};margin-bottom:14px">{tabs}</div>'
    tiles=f'<div style="display:flex;gap:12px;margin-bottom:12px">'+tileT(T,"I OWE","7","2 overdue",[3,4,4,5,6,7],T["acc"])+tileT(T,"WAITING ON","3","1 stale",[2,2,3,3,3,3],T["ind"])+tileT(T,"OPEN QUESTIONS","2","same one, 3 meetings",[1,1,1,2,2,2],T["warn"])+'</div>'
    reasons="".join(f'<div style="display:flex;gap:10px;align-items:center;padding:8px 0;border-top:1px solid {T["line"]}"><span style="width:8px;height:8px;border-radius:4px;background:{c};flex:none"></span><div style="flex:1"><div style="font-weight:500">{t}</div><div style="color:{T["sub"]};font-size:12px">{s}</div></div></div>' for c,t,s in ((T["warn"],"The same question came up in 3 meetings","“Who signs off on the cutover?” Feb 18, Feb 25, Mar 3"),(T["amb"],"4 action items are more than 7 days old","Marcus 2, Priya 1, Dana 1"),(T["sub"],"Next meeting is today at 12:30","Brief ready · 4 new emails")))
    vals=[8,9,11,12,14,17]; mx=max(vals)
    bars="".join(f'<div style="flex:1;display:flex;flex-direction:column;align-items:center;gap:4px;justify-content:flex-end"><span style="{MONO}font-size:11px;color:{T["sub"]}">{v}</span><div style="width:100%;height:{round(v/mx*70)}px;background:{T["warn"] if i==5 else T["proj"][0]};border-radius:4px;opacity:{1 if i==5 else .7}"></div><span style="font-size:10px;color:{T["sub"]}">W{i+1}</span></div>' for i,v in enumerate(vals))
    p1=panelT(T,"FACTS THIS WEEK",reasons,"flex:1.3;")
    p2=panelT(T,"OPEN ITEMS, LAST 6 WEEKS",f'<div style="display:flex;gap:8px;align-items:flex-end;height:110px">{bars}</div><div style="color:{T["sub"]};font-size:12px;margin-top:10px;line-height:1.4">Rising since mid-February. Computed on this Mac.</div>',"flex:1;")
    return hdr+tiles+f'<div style="display:flex;gap:12px">{p1}{p2}</div>'

def tokens():
    def sw(c,n,h,ink): return f'<div style="flex:1;min-width:0"><div style="height:46px;border-radius:8px;background:{c};border:1px solid rgba(128,128,128,.35)"></div><div style="font-weight:600;margin-top:4px;color:{ink}">{n}</div><div style="{MONO}font-size:11px;color:{ink};opacity:.8">{h}</div></div>'
    def col(T):
        names=(("bg","Background"),("panel","Panel"),("line","Line"),("ink","Text"),("sub","Secondary"),("acc","Accent"),("warn","Warning"))
        r1="".join(sw(T[k],n,T[k],T["ink"]) for k,n in names)
        r2="".join(sw(c,PN[i].split()[0],c,T["ink"]) for i,c in enumerate(T["proj"]))
        return f'<div style="background:{T["bg"]};color:{T["ink"]};border-radius:12px;padding:16px;border:1px solid {T["border"]}"><div style="font-weight:600;font-size:15px;margin-bottom:10px">{T["name"]}</div><div style="display:flex;gap:8px;margin-bottom:12px">{r1}</div><div style="font-size:11px;font-weight:600;letter-spacing:.08em;color:{T["sub"]};margin-bottom:6px">PROJECT HUES</div><div style="display:flex;gap:8px">{r2}</div></div>'
    ty=(f'<div style="display:flex;gap:28px;align-items:flex-end;padding:6px 4px"><div><div style="{MONO}font-size:34px;font-weight:500">18</div><div style="color:{SUB};font-size:12px">Numbers · JetBrains Mono 34</div></div><div><div style="font-size:24px;font-weight:600">Home</div><div style="color:{SUB};font-size:12px">Title · Inter 600 24</div></div><div><div style="font-size:13px">Send the revised SOW</div><div style="color:{SUB};font-size:12px">Body · Inter 13</div></div><div><div style="font-size:11px;font-weight:600;letter-spacing:.08em">DUE THIS WEEK</div><div style="color:{SUB};font-size:12px">Label · Inter 600 11, spaced capitals</div></div></div>')
    rules=("Numbers are the heroes: mono, large, one colour per meaning.","Colour means something: teal = mine, orange = overdue, indigo = waiting, amber = soon.","Every project has one hue, used for its dot, bars and nothing else.","Status always has words, never colour alone.","Light is the default; dark is an option. Same layout in both: light uses deeper tones, not an inverted palette.")
    rl="".join(f'<div style="padding:5px 0;border-top:1px solid {LINE}">{r}</div>' for r in rules)
    return (f'<div style="width:1080px;height:880px;box-sizing:border-box;background:#fff;font-family:Inter,system-ui,sans-serif;color:{INK};font-size:13px;padding:24px 28px;display:flex;flex-direction:column;gap:14px"><div style="font-size:22px;font-weight:600">Direction B: colours and type</div>{col(TH["dark"])}{col(TH["light"])}<div>{ty}</div><div>{rl}</div></div>')

def comps():
    def col(T):
        data=tileT(T,"I OWE","18","up 3 since Monday",[9,11,12,14,15,18],T["acc"]).replace("flex:1;","")
        brow=f'<div style="display:flex;align-items:center;gap:12px;padding:8px 0;border-top:1px solid {T["line"]}"><span style="width:8px;height:8px;border-radius:4px;background:{T["proj"][0]}"></span><span style="width:90px;font-weight:500">Northwind</span><div style="flex:1;display:flex;gap:3px;height:10px"><div style="width:77px;background:{T["proj"][0]};border-radius:3px"></div><div style="width:33px;background:{T["proj"][0]};opacity:.35;border-radius:3px"></div></div><span style="{MONO}font-size:12px;color:{T["sub"]}">7 owed</span></div>'
        chips=" ".join(cT(T,t,k) for t,k in (("Call","i"),("Email","a"),("3d overdue","w"),("On track","o"),("Typed","n")))
        btns=f'{btnT(T,"Add item",True)} {btnT(T,"Brief")}'
        chk=f'<div style="display:flex;align-items:center;gap:10px"><span style="width:16px;height:16px;border-radius:5px;border:1.5px solid {T["sub"]}"></span><span>Send the revised statement of work</span><span style="flex:1"></span><span style="{MONO}font-size:12px;color:{T["warn"]}">3d overdue</span></div>'
        seg=f'<div style="display:inline-flex;border:1px solid {T["line"]};border-radius:8px;overflow:hidden"><span style="background:{T["sel"] if T["name"]=="Dark" else T["acc"]};color:{T["acc"] if T["name"]=="Dark" else T["onacc"]};padding:5px 14px;font-weight:600">I owe 18</span><span style="background:{T["panel"]};color:{T["sub"]};padding:5px 14px">Owed to me 9</span></div>'
        def lab(t): return f'<div style="font-size:11px;font-weight:600;letter-spacing:.08em;color:{T["sub"]};margin:14px 0 6px">{t}</div>'
        return f'<div style="flex:1;background:{T["bg"]};color:{T["ink"]};padding:22px;box-sizing:border-box">{lab("STAT TILE").replace("margin:14px 0 6px","margin:0 0 6px")}{data}{lab("PROJECT BAR")}{brow}{lab("CHIPS")}<div style="display:flex;gap:6px;flex-wrap:wrap">{chips}</div>{lab("BUTTONS AND TOGGLE")}<div style="display:flex;gap:8px;align-items:center;margin-bottom:10px">{btns}</div>{seg}{lab("ROW")}{chk}</div>'
    return f'<div style="width:1080px;height:720px;display:flex;border-radius:12px;overflow:hidden;font-family:Inter,system-ui,sans-serif;font-size:13px;border:1px solid #c9ccd4">{col(TH["dark"])}{col(TH["light"])}</div>'

add("B-tokens.dc.html","B: colours and type",tokens(),0,0,h=880)
add("B-components.dc.html","B: components, dark and light",comps(),1160,0)
for j,(nm,fn,tt) in enumerate((("home",homeT,"Home"),("owe",oweT,"I Owe"),("proj",projT,"Project"))):
    for k,key in enumerate(("dark","light")):
        T=TH[key]
        add(f"B-{nm}-{key}.dc.html",f"B {tt}: {T['name']}",winT(T,sideT(T,{"home":"Home","owe":"I Owe","proj":"Northwind"}[nm])+mainT(T,fn(T))),k*1160,1000+j*840)
# ---------- round 9: project management (Direction B dark, status set by hand) ----------
T9 = TH["light"]
def hdr9(T, tab, status="At risk", sub="12 meetings · 18 email threads · 4 people"):
    stk = {"On track":"o","At risk":"w","Stalled":"n"}[status]
    bg,fg = T["chip"][stk]
    st = f'<span style="display:flex;align-items:center;gap:6px;background:{bg};color:{fg};border-radius:8px;padding:4px 10px;font-weight:600">{status.upper()} <span style="font-size:10px">▾</span></span>'
    tabs = "".join(f'<span style="padding:8px 2px;margin-right:18px;color:{T["acc"] if t==tab else T["sub"]};font-weight:{600 if t==tab else 400};border-bottom:2px solid {T["acc"] if t==tab else "transparent"}">{t}</span>' for t in ("Overview","Commitments","Meetings","Decisions","Plan","Update","Email"))
    return (f'<div style="display:flex;align-items:center;gap:10px;margin-bottom:2px"><span style="width:12px;height:12px;border-radius:6px;background:{T["proj"][0]}"></span><span style="font-size:24px;font-weight:600">Northwind</span>{st}<span style="color:{T["sub"]};font-size:12px">set by you</span><span style="flex:1"></span>{btnT(T,"Brief")}{btnT(T,"Add item",True)}</div>'
            f'<div style="color:{T["sub"]};margin-bottom:8px">{sub}</div><div style="display:flex;border-bottom:1px solid {T["line"]};margin-bottom:14px">{tabs}</div>')
def pm_win(T, active_proj, inner, tab, status="At risk"):
    return winT(T, sideT(T, active_proj) + mainT(T, hdr9(T, tab, status) + inner))
def segT(T, items, sel):
    parts = "".join(f'<span style="padding:5px 12px;font-weight:{600 if t==sel else 500};background:{T["sel"] if t==sel else T["panel"]};color:{T["acc"] if t==sel else T["sub"]}">{t}</span>' for t in items)
    return f'<div style="display:inline-flex;border:1px solid {T["line"]};border-radius:8px;overflow:hidden">{parts}</div>'
def kvT(T, rows): return "".join(f'<div style="display:flex;justify-content:space-between;padding:4px 0"><span>{a}</span><span style="{MONO}color:{T["sub"]}">{b}</span></div>' for a,b in rows)
def srcc(T, t): return cT(T, t, "i")
def hline(T): return f"border-top:1px solid {T['line']};"

# 1 weekly update
def usec(T, title, items):
    li = "".join(f'<div style="display:flex;gap:8px;align-items:center;padding:3px 0"><span style="color:{T["sub"]}">•</span><span style="flex:1">{t}</span>{srcc(T,s)}</div>' for t,s in items)
    return f'<div style="padding:10px 0;{hline(T)}"><div style="color:{T["sub"]};font-size:11px;font-weight:600;letter-spacing:.08em;margin-bottom:4px">{title}</div>{li}</div>'
draft = (f'<div style="display:flex;align-items:center;gap:12px;margin-bottom:10px"><span style="font-weight:600">Status</span>{segT(T9,("On track","At risk","Stalled","Done"),"At risk")}<span style="color:{T9["sub"]};font-size:12px">You choose. The draft never changes it.</span></div>'
  f'<div style="border:1px solid {T9["line"]};border-radius:8px;padding:10px 12px;line-height:1.45;margin-bottom:6px">Cutover is on for Friday night. Sign-off on the test plan is the one open dependency.</div>'
  + usec(T9,"PROGRESS",(("Test plan finalised","Standup, Tue"),("Invoice template drafted by Priya","Email, Mar 3")))
  + usec(T9,"DECISIONS",(("Cutover moved from Thursday to Friday night","Standup, Tue"),))
  + usec(T9,"RISKS AND ISSUES",(("No approver named for the cutover","3 meetings"),))
  + usec(T9,"NEXT WEEK",(("Freeze the runbook Thursday","Plan"),("Run the rehearsal","Atlas sync")))
  + usec(T9,"ASKS",(("Dana: sign off on the test plan by Thursday","Open item"),)))
side1 = (panelT(T9,"FACTS THIS WEEK",kvT(T9,(("Items closed","6"),("New items","4"),("Overdue","2"),("Older than 7 days","4"),("Emails","9"),("Meetings","2"))),"margin-bottom:12px;")
  + panelT(T9,"SEND TO",f'<div style="padding:3px 0">Dana · sponsor</div><div style="padding:3px 0">Priya · billing</div><div style="color:{T9["sub"]};font-size:12px;margin:6px 0 10px">From Stakeholders. Change anytime.</div><div style="display:flex;gap:8px;flex-wrap:wrap">{btnT(T9,"Copy",True)}{btnT(T9,"Email draft")}{btnT(T9,"Regenerate")}</div>',"margin-bottom:12px;")
  + f'<div style="color:{T9["sub"]};font-size:12px;line-height:1.45">Written on this Mac from the week’s calls and emails. You edit it before it goes anywhere.</div>')
b1 = pm_win(T9,"Northwind",f'<div style="display:flex;gap:14px"><div style="flex:1;min-width:0">{panelT(T9,"WEEKLY UPDATE · DRAFT, WEEK OF MARCH 3",draft)}</div><div style="width:250px;flex:none">{side1}</div></div>',"Update")
add("PM-update.dc.html","PM: weekly status update",b1,0,0)

# 2 milestones
def mrow(T, name, date, cd, st, stk, open_, first=False):
    bg,fg = T["chip"][stk]
    return f'<div style="display:flex;align-items:center;gap:12px;padding:9px 0;{"" if first else hline(T)}"><span style="width:160px;font-weight:500">{name}</span><span style="{MONO}width:76px;color:{T["sub"]};font-size:12px">{date}</span><span style="{MONO}width:76px;font-size:12px">{cd}</span><span style="width:104px"><span style="background:{bg};color:{fg};border-radius:6px;padding:2px 8px;font-size:11px;font-weight:600">{st} ▾</span></span><span style="flex:1;min-width:0;color:{T["sub"]};font-size:12px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis">{open_}</span></div>'
dots = ""
for lab_,pos,col in (("Vendor access","6%",T9["sub"]),("Test plan","22%",T9["acc"]),("Freeze","22%",T9["acc"]),("Cutover","30%",T9["warn"]),("Hypercare ends","74%",T9["sub"]),("Close-out","94%",T9["sub"])):
    pass
tl = (f'<div style="position:relative;height:58px;margin:2px 8px 0"><div style="position:absolute;left:0;right:0;top:30px;height:2px;background:{T9["line"]}"></div><div style="position:absolute;left:0;width:22%;top:30px;height:2px;background:{T9["acc"]}"></div>'
  + "".join(f'<div style="position:absolute;left:{p};top:22px;width:16px;height:16px;border-radius:8px;background:{c};margin-left:-8px;border:2px solid {T9["panel"]}"></div><div style="position:absolute;left:{p};top:{0 if i%2==0 else 42}px;transform:translateX(-50%);white-space:nowrap;font-size:11px;color:{T9["sub"]}">{l}</div>' for i,(l,p,c) in enumerate((("Vendor access · Feb 28","9%",T9["sub"]),("Test plan · Mar 6","22%",T9["acc"]),("Cutover · Mar 7","34%",T9["warn"]),("Hypercare ends · Mar 21","68%",T9["sub"]),("Close-out · Mar 31","90%",T9["sub"])))) + '</div>')
mrows = (mrow(T9,"Vendor access granted","Feb 28","done","Done","o","all closed",True)+mrow(T9,"Test plan sign-off","Thu Mar 6","in 2 days","In progress","i","2 open · Dana")+mrow(T9,"Runbook freeze","Thu Mar 6","in 2 days","Not started","n","3 open")+mrow(T9,"Cutover","Fri Mar 7","in 3 days","In progress","i","5 open")+mrow(T9,"Hypercare ends","Mar 21","in 17 days","Not started","n","none yet"))
plan_seg = lambda sel: f'<div style="margin-bottom:12px">{segT(T9,("Milestones","Risks and issues","People","Resources"),sel)}</div>'
home_card = panelT(T9,"HOW IT SHOWS ON HOME",f'<div style="display:flex;align-items:center;gap:8px;padding:4px 0"><span style="width:8px;height:8px;border-radius:4px;background:{T9["proj"][0]}"></span><span style="flex:1">Northwind</span><span style="{MONO}font-size:12px;color:{T9["warn"]}">Cutover · 3 days</span></div><div style="display:flex;align-items:center;gap:8px;padding:4px 0"><span style="width:8px;height:8px;border-radius:4px;background:{T9["proj"][1]}"></span><span style="flex:1">Atlas Migration</span><span style="{MONO}font-size:12px;color:{T9["sub"]}">Rehearsal · 9 days</span></div>',"margin-bottom:12px;")
b2 = pm_win(T9,"Northwind",plan_seg("Milestones")+f'<div style="display:flex;gap:14px"><div style="flex:1;min-width:0">{panelT(T9,"TIMELINE",tl,"margin-bottom:12px;")}{panelT(T9,"MILESTONES",mrows)}</div><div style="width:250px;flex:none">{home_card}{panelT(T9,"LINKING",f"<div style=\"line-height:1.45\">Any commitment can be linked to a milestone. “Send the revised SOW” counts toward Cutover.</div>","margin-bottom:12px;")}{btnT(T9,"Add milestone",True)}</div></div>',"Plan")
add("PM-milestones.dc.html","PM: milestones",b2,1160,0)

# 3 risks and issues
def rrow(T, typ, title, sev, owner, nxt, age, first=False):
    tk = "w" if typ=="Issue" else "a"
    sk = {"High":"w","Medium":"a","Low":"n"}[sev]
    return f'<div style="display:flex;align-items:center;gap:10px;padding:9px 0;{"" if first else hline(T)}"><span style="width:60px">{cT(T,typ,tk)}</span><div style="flex:1;min-width:0"><div style="font-weight:500">{title}</div><div style="color:{T["sub"]};font-size:12px;margin-top:2px">Next: {nxt}</div></div><span style="width:74px">{cT(T,sev+" ▾",sk)}</span><span style="width:70px;color:{T["sub"]}">{owner}</span><span style="{MONO}width:50px;text-align:right;color:{T["sub"]};font-size:12px">{age}</span></div>'
sug_rows = "".join(f'<div style="display:flex;align-items:center;gap:10px;padding:8px 0;{"" if i==0 else hline(T9)}"><div style="flex:1"><div style="font-weight:500">{t}</div><div style="color:{T9["sub"]};font-size:12px;margin-top:2px">“{q}”</div></div>{srcc(T9,s)}{btnT(T9,"Add",True)}{btnT(T9,"Dismiss")}</div>' for i,(t,q,s) in enumerate((("Risk: vendor may not be ready Friday","If they miss the window we slip a week.","Atlas sync, Mon"),("Issue: staging login keeps failing","Still can’t get into staging.","Email, Marcus"),("Risk: billing contact is unclear","Not sure if it’s Priya or Marcus.","Review, Mar 3"))))
sug_p = panelT(T9,"SUGGESTED FROM CALLS AND EMAIL · 3",sug_rows,"margin-bottom:12px;")
log = (rrow(T9,"Issue","Staging environment is unstable","High","Marcus","ask vendor for a fix","4d",True)+rrow(T9,"Risk","No approver named for the cutover","High","You","assign one in People","12d")+rrow(T9,"Risk","Invoice template not final before billing starts","Medium","Priya","review with Dana","9d")+rrow(T9,"Risk","Vendor access ends before hypercare","Low","Jordan","confirm end date","20d"))
b3 = pm_win(T9,"Northwind",plan_seg("Risks and issues")+sug_p+panelT(T9,"LOG · SEVERITY IS YOURS TO SET",log),"Plan")
add("PM-risks.dc.html","PM: risks and issues",b3,2320,0)

# 4 stakeholders
def prowx(T, name, role, rk, decides, last, owes, first=False):
    return f'<div style="display:flex;align-items:center;gap:12px;padding:9px 0;{"" if first else hline(T)}"><span style="width:30px;height:30px;border-radius:15px;background:{T["sel"]};display:flex;align-items:center;justify-content:center;font-weight:600;flex:none">{name[0]}</span><div style="width:110px"><b>{name}</b></div><span style="width:110px">{cT(T,role+" ▾",rk)}</span><span style="flex:1;color:{T["sub"]}">{decides}</span><span style="width:90px;color:{T["sub"]};font-size:12px">{last}</span><span style="width:120px;{MONO}font-size:12px">{owes}</span></div>'
warn_p = f'<div style="display:flex;align-items:center;gap:12px;background:{T9["chip"]["w"][0]};border-radius:12px;padding:12px 16px;margin-bottom:12px"><div style="flex:1"><b style="color:{T9["chip"]["w"][1]}">No one is named to approve the cutover.</b><div style="color:{T9["ink"]};font-size:12px;margin-top:2px">“Who signs off?” came up Feb 18, Feb 25 and Mar 3.</div></div>{btnT(T9,"Assign approver",True)}</div>'
ppl = (prowx(T9,"Dana","Sponsor","i","Budget, scope, go-live","9 days ago","owes you 2",True)+prowx(T9,"Priya","Contributor","n","Invoice template, billing","2 days ago","owes you 1")+prowx(T9,"Marcus","Contributor","n","Cutover window, bridge","Tuesday","owes you 2 · you 1")+prowx(T9,"Jordan","Approver","o","Storage and vendor access","5 days ago","you owe 1")+prowx(T9,"Sam","Informed","n","Gets the weekly update","2 weeks ago","none"))
legend = panelT(T9,"ROLES YOU CAN USE",kvT(T9,(("Sponsor","funds and owns the outcome"),("Approver","signs off specific things"),("Contributor","does the work"),("Informed","just needs updates")))+f'<div style="color:{T9["sub"]};font-size:12px;margin-top:8px">Add your own roles in Settings.</div>',"margin-bottom:12px;")
b4 = pm_win(T9,"Northwind",plan_seg("People")+warn_p+f'<div style="display:flex;gap:14px"><div style="flex:1;min-width:0">{panelT(T9,"PEOPLE ON NORTHWIND · ROLES ARE YOURS TO SET",ppl)}</div><div style="width:250px;flex:none">{legend}{panelT(T9,"WEEKLY UPDATE GOES TO",f"<div style=\"padding:3px 0\">Dana</div><div style=\"padding:3px 0\">Priya</div><div style=\"padding:3px 0\">Sam</div>")}</div></div>',"Plan")
add("PM-stakeholders.dc.html","PM: stakeholders and approvals",b4,0,840)

# 5 blocked-by
def brow(T, t, blk, blk_age, first=False):
    return (f'<div style="display:flex;align-items:center;gap:10px;padding:9px 0;{"" if first else hline(T)}"><span style="width:16px;height:16px;border-radius:5px;border:1.5px solid {T["sub"]};flex:none"></span><div style="flex:1;min-width:0"><div style="font-weight:500">{t}</div><div style="display:flex;gap:6px;margin-top:4px">{cT(T,"Blocked","w")}<span style="color:{T["sub"]};font-size:12px">by {blk}</span></div></div><span style="{MONO}font-size:12px;color:{T["warn"]}">{blk_age}</span></div>')
blocked = (brow(T9,"Send the revised statement of work","Dana: sign off on the test plan","7d",True)+brow(T9,"Freeze the runbook","Dana: sign off on the test plan","7d")+brow(T9,"Start billing setup","Priya: share the invoice template","14d"))
free = "".join(f'<div style="display:flex;align-items:center;gap:10px;padding:9px 0;{hline(T9)}"><span style="width:16px;height:16px;border-radius:5px;border:1.5px solid {T9["sub"]};flex:none"></span><span style="flex:1;font-weight:500">{t}</span><span style="{MONO}font-size:12px;color:{T9["sub"]}">{d}</span></div>' for t,d in (("Reply to Dana: test plan sign-off","today"),("Confirm the cutover window with Marcus","no date")))
seg5 = f'<div style="display:flex;gap:10px;align-items:center;margin-bottom:12px">{segT(T9,("All 7","Blocked 3","Ready 4"),"Blocked 3")}<span style="color:{T9["sub"]};font-size:12px">Blocked items hide from your daily list until the blocker is done.</div>'
def chain(T):
    node = lambda t,s,c: f'<div style="border:1px solid {c};border-radius:10px;padding:8px 10px"><div style="font-weight:500">{t}</div><div style="color:{T["sub"]};font-size:12px;margin-top:2px">{s}</div></div>'
    link = f'<div style="display:flex;align-items:center;gap:8px;padding-left:18px;color:{T["sub"]};font-size:12px"><div style="width:2px;height:22px;background:{T["line"]}"></div>waits for</div>'
    return node("Send the revised statement of work","You · Northwind",T["line"])+link+node("Sign off on the test plan","Dana · 7 days · asked Feb 28",T["warn"])+link+node("Reply to Dana: test plan sign-off","You · due today",T["acc"])
detail5 = panelT(T9,"WHY IT IS BLOCKED",chain(T9)+f'<div style="color:{T9["sub"]};font-size:12px;margin:10px 0;line-height:1.45">The blocker is on your list: a reply to Dana is what unblocks this. It unblocks automatically when that is done.</div><div style="display:flex;gap:8px">{btnT(T9,"Open the reply",True)}{btnT(T9,"Nudge Dana")}</div>')
b5 = pm_win(T9,"Northwind",seg5+f'<div style="display:flex;gap:14px"><div style="flex:1;min-width:0">{panelT(T9,"BLOCKED · 3",blocked,"margin-bottom:12px;")}{panelT(T9,"READY · 4, SHOWING 2",free)}</div><div style="width:290px;flex:none">{detail5}</div></div>',"Commitments")
add("PM-blocked.dc.html","PM: blocked-by",b5,1160,840)

# 6 decisions and scope log
def drow(T, d, t, who, src, scope, sel=False, first=False):
    bg = T["sel"] if sel else "transparent"
    sc = cT(T,"Scope change","w") if scope else ""
    return f'<div style="display:flex;align-items:center;gap:10px;padding:9px 8px;background:{bg};border-radius:8px;{"" if first else hline(T)}"><span style="{MONO}width:52px;font-size:12px;color:{T["sub"]}">{d}</span><span style="flex:1;font-weight:500">{t}</span>{sc}<span style="width:56px;color:{T["sub"]}">{who}</span><span style="width:110px;color:{T["sub"]};font-size:12px">{src}</span></div>'
dl_ = (drow(T9,"Mar 4","Cutover moves from Thursday to Friday night","Dana","Standup",True,True,True)+drow(T9,"Mar 4","Invoice template reviewed by Dana first","Priya","Email",False)+drow(T9,"Feb 25","Add rollback rehearsal to scope","Dana","Review",True)+drow(T9,"Feb 24","Billing moves to the 5th of the month","Priya","Contract review",False)+drow(T9,"Feb 18","Weekly status goes to Dana and Sam","You","Kickoff",False)+drow(T9,"Feb 11","Drop the second environment from scope","Dana","Scoping call",True))
pills = f'<div style="display:flex;gap:10px;align-items:center;margin-bottom:12px">{segT(T9,("All 18","Scope changes 3"),"All 18")}<span style="flex:1"></span><span style="color:{T9["sub"]};font-size:12px">You flag scope changes. The app only suggests.</span></div>'
det6 = (panelT(T9,"WHAT CHANGED",f'<div style="font-weight:600;margin-bottom:8px">Cutover moves to Friday night</div><div style="display:flex;gap:8px"><div style="flex:1;border:1px solid {T9["line"]};border-radius:8px;padding:8px 10px"><div style="color:{T9["sub"]};font-size:11px;font-weight:600">BEFORE</div><div>Thursday</div></div><div style="flex:1;border:1px solid {T9["acc"]};border-radius:8px;padding:8px 10px"><div style="color:{T9["acc"]};font-size:11px;font-weight:600">AFTER</div><div>Friday night</div></div></div><div style="color:{T9["sub"]};font-size:12px;margin:10px 0;line-height:1.45">“Let’s move it to Friday night so the test plan can be signed off.” Dana, Standup, Mar 4, 12:40</div>',"margin-bottom:12px;")
  + panelT(T9,"IMPACT",kvT(T9,(("Milestones moved","1"),("Commitments to update","3"),("People to tell","Dana, Priya, Sam")))+f'<div style="display:flex;gap:8px;margin-top:10px">{btnT(T9,"Add to update",True)}{btnT(T9,"Update milestone")}</div>'))
b6 = pm_win(T9,"Northwind",pills+f'<div style="display:flex;gap:14px"><div style="flex:1;min-width:0">{panelT(T9,"DECISIONS AND SCOPE CHANGES",dl_,"",12 and "8px 8px")}</div><div style="width:290px;flex:none">{det6}</div></div>',"Decisions")
add("PM-decisions.dc.html","PM: decision and scope-change log",b6,2320,840)
canvas = {"v":3,"createdOnFiles":{"v":1,"at":"2026-12-06T12:00:00Z"},"title":"TeamsWatcher: app mockups","launch":{"view":"canvas"},"pages":[],
 "boards":boards,"order":list(boards),"notes":{"t":{"x":0,"y":-260,"text":"Project Spaces, sketched on the project page","kind":"title1","maxW":2240},"t2":{"x":0,"y":2260,"text":"Eight more ideas from other apps","kind":"title1","maxW":3400},"t3":{"x":0,"y":5100,"text":"Softer card style, borrowed from a task app","kind":"title1","maxW":3400},"t4":{"x":0,"y":6120,"text":"Dropping emails in: sorting and duplicates","kind":"title1","maxW":3400},"t5":{"x":0,"y":7140,"text":"Email in daily use: projects, briefs, people, reminders","kind":"title1","maxW":3400},"t6":{"x":0,"y":9000,"text":"The central brain: what I owe, across every project","kind":"title1","maxW":3400},"t7":{"x":0,"y":10880,"text":"Punching up the look: three directions for Home","kind":"title1","maxW":3400}},"designSystems":[]}
# ---------- round 10: every working board in Direction B, light ----------
L = TH["light"]
def lab10(T, t, m="0 0 6px"): return f'<div style="color:{T["sub"]};font-size:11px;font-weight:600;letter-spacing:.08em;margin:{m}">{t}</div>'
def chk10(T): return f'<span style="width:16px;height:16px;border-radius:5px;border:1.5px solid {T["sub"]};flex:none"></span>'
def dot10(T, i, s=8): return f'<span style="width:{s}px;height:{s}px;border-radius:{s//2}px;background:{T["proj"][i]};flex:none"></span>'
def av10(T, n, s=30): return f'<span style="width:{s}px;height:{s}px;border-radius:{s//2}px;background:{T["chip"]["n"][0]};color:{T["ink"]};display:flex;align-items:center;justify-content:center;font-weight:600;flex:none">{n[0]}</span>'
def row10(T, title, sub="", right="", rc=None, first=False, lead="", extra=""):
    bt = "" if first else f"border-top:1px solid {T['line']};"
    s = f'<div style="display:flex;gap:6px;margin-top:4px;flex-wrap:wrap;align-items:center">{sub}</div>' if sub else ""
    r = f'<span style="{MONO}font-size:12px;color:{rc or T["sub"]};white-space:nowrap">{right}</span>' if right else ""
    return f'<div style="display:flex;align-items:center;gap:10px;padding:8px 0;{bt}">{lead}<div style="flex:1;min-width:0"><div style="font-weight:500">{title}</div>{s}</div>{extra}{r}</div>'
def subt(T, t): return f'<span style="color:{T["sub"]};font-size:12px">{t}</span>'
def tog10(T, on=True):
    return f'<span style="width:34px;height:20px;border-radius:10px;background:{T["acc"] if on else T["line"]};position:relative;flex:none"><span style="position:absolute;top:2px;{"right" if on else "left"}:2px;width:16px;height:16px;border-radius:8px;background:#fff"></span></span>'
def tilec(T, *a): return tileT(T, *a).replace("flex:1;", "")
def gap(h=12): return f'<div style="height:{h}px"></div>'
def screen(T, active, inner): return winT(T, sideT(T, active) + mainT(T, inner))
def two(left, right, w=270): return f'<div style="display:flex;gap:14px"><div style="flex:1;min-width:0">{left}</div><div style="width:{w}px;flex:none">{right}</div></div>'
cE = lambda T: cT(T, "Email", "a"); cC = lambda T: cT(T, "Call", "i"); cTy = lambda T: cT(T, "Typed")

# segmented control: the selected part is tinted in both themes
def segT(T, items, sel):
    parts = "".join(f'<span style="padding:5px 12px;font-weight:{600 if t==sel else 500};background:{T["chip"]["o"][0] if t==sel else T["panel"]};color:{T["chip"]["o"][1] if t==sel else T["sub"]}">{t}</span>' for t in items)
    return f'<div style="display:inline-flex;border:1px solid {T["line"]};border-radius:8px;overflow:hidden">{parts}</div>'

# --- Today
t_reply = row10(L,"Dana: test plan sign-off",cE(L)+subt(L,"Northwind"),"3 days",L["warn"],True,av10(L,"Dana",26)) + row10(L,"Priya: billing date",cE(L)+subt(L,"Northwind"),"24 days",L["warn"],False,av10(L,"Priya",26)) + row10(L,"Jordan: cutover window options",cE(L)+subt(L,"Atlas Migration"),"9 days",L["amb"],False,av10(L,"Jordan",26))
t_wait = row10(L,"Priya: invoice template",cT(L,"Email arrived Mar 3","o")+subt(L,"may answer it"),"14 days",L["warn"],True,av10(L,"Priya",26),btnT(L,"Mark done")) + row10(L,"Marcus: confirm the cutover window",subt(L,"Northwind"),"3 days",L["sub"],False,av10(L,"Marcus",26))
t_meet = row10(L,"Northwind standup",cT(L,"Brief ready","o")+cT(L,"4 new emails","a"),"12:30",L["ink"],True,dot10(L,0)) + row10(L,"Contoso ops review",cT(L,"Brief ready","o")+cT(L,"1 new email","a"),"14:00",L["ink"],False,dot10(L,2))
today_l = panelT(L,"NEEDS YOUR REPLY · 3",t_reply,"margin-bottom:12px;") + panelT(L,"WAITING ON · 5, ONE MAY BE ANSWERED",t_wait,"margin-bottom:12px;") + panelT(L,"TODAY’S MEETINGS · 3, SHOWING 2",t_meet)
today_r = tilec(L,"REPLIES OWED","3","oldest 24 days",[1,2,2,3,3,3],L["warn"]) + gap() + tilec(L,"DUE TODAY","2","1 more tomorrow",[1,1,2,1,2,2],L["amb"]) + gap() + panelT(L,"EMAIL TODAY",kvT(L,(("Filed","12"),("To review","3"),("Duplicates skipped","2"))))
add("Day-today.dc.html","Today",screen(L,"Home",titleT(L,"Today","Tuesday, March 4 · 3 meetings · 3 replies owed",btnT(L,"Draft replies"))+two(today_l,today_r,240)),0,0)

# --- Waiting On
def wgrp10(name, rows, first=False):
    return f'<div style="{"" if first else "margin-top:10px;"}"><div style="display:flex;align-items:center;gap:8px;margin-bottom:2px">{av10(L,name,26)}<b>{name}</b></div>{rows}</div>'
w_l = panelT(L,"OWED TO YOU · 9 ITEMS, 5 PEOPLE",
  wgrp10("Priya", row10(L,"Share the invoice template",cC(L)+subt(L,"Contract review · Northwind"),"14 days",L["warn"],True),True)
  + wgrp10("Marcus", row10(L,"Send the bridge details",cC(L)+subt(L,"Standup, Mar 3 · Northwind"),"9 days",L["warn"],True)+row10(L,"Confirm the cutover window",cC(L)+subt(L,"Standup, Tue · Northwind"),"3 days",L["sub"]))
  + wgrp10("Dana", row10(L,"Sign off on the test plan",cE(L)+subt(L,"Kickoff · Northwind"),"7 days",L["amb"],True))
  + wgrp10("Jordan", row10(L,"Confirm vendor access dates",cE(L)+subt(L,"Atlas Migration"),"2 days",L["sub"],True)))
w_r = panelT(L,"DRAFT NUDGE TO PRIYA",f'<div style="border:1px solid {L["line"]};border-radius:8px;padding:10px 12px;line-height:1.5">Hi Priya, a quick follow-up from our Feb 24 contract review. Could you share the invoice template when you get a moment? It is the last thing holding up billing.<br><br>Thanks!</div><div style="display:flex;gap:8px;margin-top:10px;flex-wrap:wrap">{btnT(L,"Copy",True)}{btnT(L,"Open in Mail")}{btnT(L,"Shorter")}</div><div style="color:{L["sub"]};font-size:12px;margin-top:10px;line-height:1.4">Written on this Mac. Nothing is sent until you send it.</div>')
add("Waiting-on-cards.dc.html","Waiting On",screen(L,"Waiting On",titleT(L,"Waiting on","9 items owed to you",segT(L,("By person","By project"),"By person")+btnT(L,"Draft nudges"))+two(w_l,w_r,290)),0,0)

# --- one item
d_l = (f'<div style="display:flex;align-items:center;gap:10px;margin-bottom:6px">{chk10(L)}<div style="font-size:22px;font-weight:600">Reply to Dana: test plan sign-off</div></div><div style="display:flex;gap:6px;margin:0 0 14px 26px;align-items:center">{dot10(L,0)}{subt(L,"Northwind")}{cT(L,"Due today","a")}{cE(L)}{cT(L,"In Reminders")}</div>'
  + panelT(L,"WHERE IT CAME FROM",f'<div style="border-left:3px solid {L["chip"]["i"][0]};padding-left:10px;line-height:1.5">“Is the test plan final? I need your sign-off before we lock the runbook.”<div style="color:{L["sub"]};font-size:12px;margin-top:4px">Dana · Mar 1, 09:14 · Test plan sign-off</div></div><div style="margin-top:10px;line-height:1.5">Also raised in <b>Standup, Tue</b> at 12:40: “Dana is waiting on the test plan.”</div>',"margin-bottom:12px;")
  + panelT(L,"LOOKS DONE?",f'<div style="background:{L["chip"]["o"][0]};border-radius:8px;padding:10px 12px;line-height:1.45"><b>You replied to Dana today at 08:47.</b><div style="color:{L["chip"]["o"][1]};font-size:12px;margin:2px 0 8px">“Plan is final, signing off now.”</div><div style="display:flex;gap:8px">{btnT(L,"Mark done",True)}{btnT(L,"Not yet")}</div></div>'))
d_r = panelT(L,"ACTIONS","".join(f'<div style="padding:8px 0;{"" if i==0 else "border-top:1px solid "+L["line"]+";"}font-weight:500">{t}</div>' for i,t in enumerate(("Done","Snooze to tomorrow","Move to another project","Blocked by…","Send to Reminders · Thu 9:00","Not a commitment"))),"margin-bottom:12px;") + f'<div style="color:{L["sub"]};font-size:12px;line-height:1.45">“Not a commitment” hides it and teaches the app to skip lines like it.</div>'
add("Commit-detail.dc.html","One item: why it’s here",screen(L,"I Owe",two(d_l,d_r,250)),0,0)

# --- quick add
qa_chip = lambda t: f'<span style="border:1px solid {L["line"]};background:{L["panel"]};border-radius:8px;padding:4px 10px;font-weight:500">{t}</span>'
qa10 = (f'<div style="width:600px;background:{L["panel"]};border-radius:14px;box-shadow:0 20px 60px rgba(20,23,28,.18);border:1px solid {L["line"]};overflow:hidden">'
  f'<div style="display:flex;align-items:center;gap:10px;padding:16px 18px;border-bottom:1px solid {L["line"]}">{chk10(L)}<span style="font-size:17px;flex:1">send Dana the SOW by Friday</span><span style="{MONO}color:{L["sub"]};font-size:12px">⌃⌥T</span></div>'
  f'<div style="display:flex;gap:8px;align-items:center;padding:12px 18px;flex-wrap:wrap">{qa_chip("I owe")}<span style="display:flex;align-items:center;gap:6px;border:1px solid {L["line"]};border-radius:8px;padding:4px 10px;font-weight:500">{dot10(L,0)}Northwind</span>{qa_chip("Due Friday")}<span style="color:{L["sub"]};font-size:12px;flex:1">Project guessed from Dana</span></div>'
  f'<div style="display:flex;align-items:center;gap:10px;padding:0 18px 14px">{tog10(L)}<span>Also add to Reminders</span><span style="flex:1"></span>{btnT(L,"Add",True)}</div>'
  f'<div style="background:{L["bg"]};border-top:1px solid {L["line"]};padding:10px 18px">{lab10(L,"FROM YOUR LATEST EMAIL AND CALLS","0 0 4px")}'
  + "".join(f'<div style="display:flex;align-items:center;gap:8px;padding:5px 0">{dot10(L,i)}<span style="flex:1">{t}</span>{btnT(L,"Add")}</div>' for i,t in ((0,"Ask Dana to review the invoice template"),(1,"Reply to Jordan: storage options"),(0,"Send the dial-in to the vendor"))) + '</div></div>')
add("Commit-quick-add.dc.html","Quick add from anywhere",f'<div style="width:1080px;height:720px;box-sizing:border-box;border-radius:12px;overflow:hidden;background:#e4e7ed;font-family:Inter,system-ui,sans-serif;color:{L["ink"]};font-size:13px;display:flex;justify-content:center;padding-top:150px">{qa10}</div>',0,0)

# --- search
def hit10(icn, t, sub, i):
    return f'<div style="display:flex;align-items:center;gap:10px;padding:7px 16px">{ic(icn,L["sub"])}<div style="flex:1;min-width:0"><div style="font-weight:500">{t}</div><div style="color:{L["sub"]};font-size:12px">{sub}</div></div><span style="display:flex;align-items:center;gap:6px;color:{L["sub"]};font-size:12px">{dot10(L,i)}{PN[i]}</span></div>'
pal10 = (f'<div style="width:640px;background:{L["panel"]};border-radius:14px;box-shadow:0 20px 60px rgba(20,23,28,.22);border:1px solid {L["line"]};overflow:hidden"><div style="display:flex;align-items:center;gap:10px;padding:14px 16px;border-bottom:1px solid {L["line"]}">{ic("search",L["sub"],18)}<span style="font-size:16px;flex:1">runbook</span>{segT(L,("All projects","Northwind"),"All projects")}</div>'
  + lab10(L,"RESOURCES","10px 16px 2px") + hit10("folder","Cutover runbook","~/Documents/Northwind/Cutover",0) + hit10("file","Rollback runbook.docx","~/Documents/Contoso/Ops",2)
  + lab10(L,"MEETINGS","10px 16px 2px") + hit10("mic","Northwind standup, Tuesday","“…walk through the runbook before Friday…”",0) + hit10("mic","Contoso ops review","“…the rollback runbook still needs an owner…”",2)
  + lab10(L,"DECISIONS AND COMMITMENTS","10px 16px 2px") + hit10("check","Decision: freeze the runbook on Thursday","Standup · 12:40",0) + hit10("check","Name an owner for the rollback runbook","You owe · no date",2)
  + f'<div style="padding:10px 16px;border-top:1px solid {L["line"]};color:{L["sub"]};font-size:12px;background:{L["bg"]}">Searches titles, notes, transcripts and summaries. File contents are never read.</div></div>')
srch = winT(L, sideT(L,"Home") + f'<div style="flex:1;background:{L["bg"]};position:relative;display:flex;justify-content:center;padding-top:70px"><div style="position:absolute;inset:0;background:rgba(20,23,28,.16)"></div><div style="position:relative">{pal10}</div></div>')
add("Search.dc.html","Search across projects",srch,0,0)

# --- project resources (Plan › Resources)
plan_items = ("Milestones","Risks and issues","People","Resources")
lnk = row10(L,"Status board",subt(L,"northwind.example/status")+cT(L,"in 4 meetings","i"),"",None,True,ic("link",L["sub"]),btnT(L,"Open")) + row10(L,"Staging environment",subt(L,"staging.northwind.example"),"",None,False,ic("link",L["sub"]),btnT(L,"Open")) + row10(L,"Statement of work v4",subt(L,"shared drive")+cT(L,"in 2 meetings","i"),"",None,False,ic("link",L["sub"]),btnT(L,"Open"))
snp = row10(L,"Dial-in bridge",subt(L,"+1 555 0100 · code 4821 7733"),"",None,True,ic("snip",L["sub"]),btnT(L,"Copy")) + row10(L,"Standard intro",subt(L,"Hi all, thanks for joining. Recording stays on this Mac…"),"",None,False,ic("snip",L["sub"]),btnT(L,"Copy"))
res_l = panelT(L,"LINKS · 3",lnk,"margin-bottom:12px;") + panelT(L,"SNIPPETS · 2",snp)
res_r = panelT(L,"CONTEXT NOTE",f'<div style="background:{L["chip"]["a"][0]};color:{L["chip"]["a"][1]};border-radius:8px;padding:10px;line-height:1.45">Sponsor is Dana. Avoid Friday changes. Billing contact is Priya, not Marcus.</div>',"margin-bottom:12px;") + panelT(L,"MENTIONED ON CALLS","".join(row10(L,a,subt(L,b),"",None,i==0) for i,(a,b) in enumerate((("Status board","Standup, Tue · 04:10"),("Statement of work","Review, Mar 3 · 31:02")))))
add("Main.dc.html","Project resources: links, snippets, notes",screen(L,"Northwind",hdr9(L,"Plan")+f'<div style="margin-bottom:12px">{segT(L,plan_items,"Resources")}</div>'+two(res_l,res_r,270)),0,0)

# --- brief
def bsec10(t, rows, m="14px 0 2px"): return lab10(L,t,m) + rows
brief10 = (f'<div style="width:580px;background:{L["panel"]};border:1px solid {L["line"]};border-radius:14px;box-shadow:0 12px 40px rgba(20,23,28,.12);padding:18px 20px"><div style="display:flex;align-items:center;gap:8px">{dot10(L,0,10)}<b style="font-size:17px;flex:1">Northwind standup · in 10 minutes</b>{cT(L,"Brief","i")}</div><div style="color:{L["sub"]};margin-top:2px">Last met Tuesday · with Marcus, Priya and Dana</div>'
  + bsec10("SINCE LAST TIME", row10(L,"2 decisions, 1 question still open",subt(L,"Cutover Friday night · Who signs off?"),"",None,True))
  + bsec10("FROM EMAIL · 4 NEW", row10(L,"Priya sent the invoice template draft",subt(L,"may close an item you were waiting on"),"",None,True,"",btnT(L,"Mark done")) + row10(L,"Dana asked about the test plan sign-off",cT(L,"Reply owed · 3 days","w"),"") + row10(L,"Jordan listed three cutover windows",subt(L,"Friday night preferred"),""))
  + bsec10("OWED TO YOU", row10(L,"Marcus: confirm the cutover window","","3 days",None,True) + row10(L,"Dana: sign off on the test plan","","7 days",L["amb"]))
  + f'<div style="display:flex;gap:8px;margin-top:14px;justify-content:flex-end">{btnT(L,"Open project")}{btnT(L,"Start recording",True)}</div></div>')
add("Day-brief.dc.html","Pre-meeting brief",winT(L, sideT(L,"Meetings") + f'<div style="flex:1;background:{L["bg"]};display:flex;align-items:center;justify-content:center">{brief10}</div>'),0,0)

# --- live call
tr10 = "".join(f'<div style="margin-bottom:12px"><div style="font-size:11px;color:{L["sub"]};font-weight:600">{w} <span style="{MONO}font-weight:400">{t}</span></div><div style="line-height:1.5">{x}</div></div>' for w,t,x in (("Marcus","12:38","So the cutover is still Friday night, assuming staging passes."),("You","12:39","Right. Dana asked for the runbook to be frozen first."),("Marcus","12:40","I’ll send the bridge details. Can someone share the status board?"),("Priya","12:41","One sec, pulling it up.")))
live_l = (f'<div style="display:flex;align-items:center;gap:8px;margin-bottom:12px"><span style="width:10px;height:10px;border-radius:5px;background:#d93025"></span><span style="font-weight:600;font-size:18px;white-space:nowrap">Northwind standup</span><span style="{MONO}color:{L["sub"]};white-space:nowrap">12:41</span><span style="color:{L["sub"]};white-space:nowrap">· recording</span><span style="flex:1"></span><span style="white-space:nowrap">{btnT(L,"Bookmark ⌃⌥B")}</span>{btnT(L,"Stop")}</div>'
  + panelT(L,"LIVE TRANSCRIPT",tr10+f'<div style="background:{L["chip"]["i"][0]};color:{L["chip"]["i"][1]};border-radius:8px;padding:10px;line-height:1.45">Heard “status board” and “runbook”. Both are in this project’s resources, one click away.</div>'))
live_r = panelT(L,"MENTIONED NOW",row10(L,"Status board","","",None,True,ic("link",L["sub"]),btnT(L,"Open"))+row10(L,"Cutover runbook","","",None,False,ic("folder",L["sub"]),btnT(L,"Reveal")),"margin-bottom:12px;") + panelT(L,"SNIPPETS",row10(L,"Dial-in bridge","","",None,True,ic("snip",L["sub"]),btnT(L,"Copy")),"margin-bottom:12px;") + panelT(L,"YOU OWE ON THIS PROJECT",row10(L,"Send the revised SOW","","3d overdue",L["warn"],True)+row10(L,"Reply to Dana","","today",L["amb"]))
add("Live-call.dc.html","Live call",screen(L,"Meetings",two(live_l,live_r,280)),0,0)

# --- ask
ans10 = (f'<div style="width:660px;background:{L["panel"]};border-radius:14px;box-shadow:0 20px 60px rgba(20,23,28,.16);border:1px solid {L["line"]};overflow:hidden"><div style="display:flex;align-items:center;gap:10px;padding:14px 16px;border-bottom:1px solid {L["line"]}">{ic("search",L["sub"],18)}<span style="font-size:15px;flex:1">What did Priya say about the invoice template?</span>{segT(L,("Meetings + email","Meetings"),"Meetings + email")}</div>'
  f'<div style="padding:16px 18px;line-height:1.6">Priya took on the invoice template in the Feb 24 contract review. On Mar 3 she emailed a draft and asked that Dana review it before the runbook freeze on Thursday. Nothing in the thread says it has been approved yet.'
  f'<div style="display:flex;gap:6px;flex-wrap:wrap;margin-top:12px">{cT(L,"Meeting · Contract review, Feb 24","i")}{cT(L,"Email · Invoice template, Mar 3","a")}{cT(L,"Email · Billing contacts, Feb 26","a")}</div></div>'
  f'<div style="display:flex;gap:8px;padding:12px 16px;border-top:1px solid {L["line"]};background:{L["bg"]};align-items:center">{btnT(L,"Draft a reply to Priya",True)}{btnT(L,"Add: review with Dana")}<span style="flex:1"></span><span style="color:{L["sub"]};font-size:12px">Answered on this Mac · <span style="{MONO}">⌃⌥A</span></span></div></div>')
add("Day-ask.dc.html","Ask across meetings and email",winT(L, sideT(L,"Meetings") + f'<div style="flex:1;background:{L["bg"]};display:flex;align-items:center;justify-content:center">{ans10}</div>'),0,0)

# --- person
def tl10(kind, t, s, d, first=False):
    k = cT(L,"Meeting","i") if kind=="m" else cT(L,"Email","a")
    return row10(L,t,k+subt(L,s),d,None,first)
p_l = (f'<div style="display:flex;align-items:center;gap:14px;margin-bottom:14px">{av10(L,"Priya",44)}<div style="flex:1"><div style="font-size:22px;font-weight:600">Priya</div><div style="color:{L["sub"]}">Billing · Northwind · priya@northwind.example</div></div>{btnT(L,"Draft email")}{btnT(L,"Add note")}</div>'
  + f'<div style="display:flex;gap:12px;margin-bottom:12px">' + tileT(L,"LAST MEETING","6 wk","usually every 2 weeks",[3,2,2,1,1,1],L["sub"]) + tileT(L,"LAST EMAIL","2 d","email counts as contact",[1,1,2,2,3,3],L["acc"]) + '</div>'
  + panelT(L,"TIMELINE · MEETINGS AND EMAIL", tl10("e","Re: Invoice template for March","sent the draft","Mar 3",True)+tl10("e","Billing contacts","Priya handles invoices","Feb 26")+tl10("m","Contract review","will own the invoice template","Feb 24")))
p_r = panelT(L,"PRIYA OWES YOU",row10(L,"Invoice template",cT(L,"Email arrived Mar 3","o"),"14 days",L["warn"],True)+f'<div style="display:flex;gap:8px;margin-top:6px">{btnT(L,"Mark done",True)}{btnT(L,"Not yet")}</div>',"margin-bottom:12px;") + panelT(L,"YOU OWE PRIYA",row10(L,"Reply about the billing date",subt(L,"her Feb 11 email"),"24 days",L["warn"],True),"margin-bottom:12px;") + panelT(L,"ROLE AND PROJECTS",kvT(L,(("Role on Northwind","Contributor ▾"),("Meetings","5"),("Email threads","7"))))
add("Day-person.dc.html","Person: meetings and email together",screen(L,"People",two(p_l,p_r,270)),0,0)

# --- project email tab
def th10(who, subj, summ, chips, right, first=False, sel=False):
    bg = f"background:{L['chip']['o'][0]};" if sel else ""
    bt = "" if first else f"border-top:1px solid {L['line']};"
    return f'<div style="padding:8px 8px;border-radius:8px;{bg}{bt}"><div style="display:flex;gap:8px;align-items:center"><b style="flex:1">{subj}</b><span style="{MONO}color:{L["sub"]};font-size:12px">{right}</span></div><div style="color:{L["sub"]};font-size:12px;margin:2px 0 5px">{who} · {summ}</div><div style="display:flex;gap:6px;flex-wrap:wrap">{chips}</div></div>'
ths = (th10("Priya","Re: Invoice template for March","Draft attached, wants Dana’s view first.",cT(L,"May close a waiting item","o")+cT(L,"Contract review","i"),"Mar 3",True,True)
  + th10("Dana","Test plan sign-off","Asks if the plan is final.",cT(L,"You owe a reply · 3 days","w")+cT(L,"Standup, Tue","i"),"Mar 1")
  + th10("Marcus","Fwd: bridge details","Dial-in for Friday, same as the snippet.",cT(L,"Copy of an email filed Mar 1"),"Mar 1")
  + th10("Jordan","Cutover window options","Three options, Friday night preferred.",cT(L,"Decision found","i"),"Feb 28"))
em_r = panelT(L,"WHAT THIS THREAD ADDS",f'<div style="line-height:1.5">Priya sent the invoice template draft and asks that Dana review it before the runbook freeze on Thursday.</div>',"margin-bottom:12px;") + panelT(L,"FOUND IN THIS EMAIL",row10(L,"Closes: Ask Priya for the template","","",None,True,"",btnT(L,"Mark done",True))+row10(L,"New: ask Dana to review it","","",None,False,"",btnT(L,"Add"))+row10(L,"Date: Thursday, runbook freeze","","",None,False,"",btnT(L,"Remind")),"margin-bottom:12px;") + f'<div style="display:flex;gap:8px">{btnT(L,"Draft reply",True)}{btnT(L,"Open in Outlook")}</div>'
add("Day-project-email.dc.html","Project: Email tab",screen(L,"Northwind",hdr9(L,"Email")+f'<div style="display:flex;gap:10px;align-items:center;margin-bottom:12px">{segT(L,("All 18","Needs reply 2","Waiting 3"),"All 18")}<span style="flex:1"></span>{btnT(L,"Drop emails here")}</div>'+two(panelT(L,"",ths,"","8px 8px"),em_r,290)),0,0)

# --- notifications and reminders
def ban10(title, body, a1, a2=""):
    b2 = btnT(L,a2) if a2 else ""
    return (f'<div style="width:360px;background:{L["panel"]};border-radius:14px;box-shadow:0 8px 24px rgba(20,23,28,.14);border:1px solid {L["line"]};padding:12px 14px;margin-bottom:12px"><div style="display:flex;align-items:center;gap:8px;margin-bottom:4px"><span style="width:18px;height:18px;border-radius:5px;background:{L["acc"]};display:flex;align-items:center;justify-content:center">{ic("mic","#fff",12)}</span><span style="font-size:12px;color:{L["sub"]};flex:1">TeamsWatcher</span><span style="font-size:12px;color:{L["sub"]}">now</span></div>'
            f'<div style="font-weight:600">{title}</div><div style="color:{L["sub"]};line-height:1.4;margin:2px 0 8px">{body}</div><div style="display:flex;gap:8px">{btnT(L,a1,True)}{b2}</div></div>')
rem10 = (f'<div style="width:380px;background:{L["panel"]};border-radius:12px;box-shadow:0 12px 36px rgba(20,23,28,.16);border:1px solid {L["line"]};overflow:hidden"><div style="padding:14px 16px;border-bottom:1px solid {L["line"]}"><div style="font-size:16px;font-weight:600">Reminders</div><div style="color:{L["sub"]};font-size:12px">TeamsWatcher · Northwind</div></div>'
  + "".join(f'<div style="display:flex;gap:10px;padding:10px 16px;border-top:1px solid {L["line"]}"><span style="width:16px;height:16px;border-radius:8px;border:1.5px solid {L["sub"]};flex:none;margin-top:2px"></span><div style="flex:1"><div style="font-weight:500">{t}</div><div style="color:{L["sub"]};font-size:12px;margin-top:2px">{s}</div></div></div>' for t,s in (("Reply to Dana: test plan sign-off","Thursday 9:00 · from an email"),("Ask Dana to review the invoice template","Thursday 9:00 · from Priya’s email"),("Check the runbook is frozen","Thursday 16:00 · from the standup"),("Follow up with Marcus: bridge details","Friday 10:00 · from an email")))
  + f'<div style="padding:10px 16px;color:{L["sub"]};font-size:12px;background:{L["bg"]}">Only dated items go to Reminders. Undated ones stay in TeamsWatcher.</div></div>')
bans10 = ban10("Priya replied: invoice template","This may answer “Ask Priya for the template”. Mark it done?","Mark done","Open") + ban10("Reply owed to Dana · 3 days","Test plan sign-off. Remind you Thursday morning?","Remind Thursday","Dismiss") + ban10("Northwind standup in 10 minutes","4 new emails since last time. The brief is ready.","Open brief") + ban10("Friday digest is ready","Includes 31 emails across 3 projects.","Open digest")
add("Day-notifications.dc.html","Notifications and Reminders",f'<div style="width:1080px;height:720px;box-sizing:border-box;border-radius:12px;overflow:hidden;background:#e4e7ed;font-family:Inter,system-ui,sans-serif;color:{L["ink"]};font-size:13px;display:flex;padding:36px 44px;gap:44px;justify-content:space-between"><div style="padding-top:16px">{rem10}</div><div>{bans10}</div></div>',0,0)

# --- duplicate emails
def case10(n, title, how, res, k, detail):
    return panelT(L,"",f'<div style="display:flex;align-items:center;gap:10px"><span style="{MONO}width:24px;height:24px;border-radius:12px;background:{L["chip"]["n"][0]};display:flex;align-items:center;justify-content:center;font-weight:600;font-size:12px">{n}</span><b style="flex:1">{title}</b>{cT(L,res,k)}</div><div style="color:{L["sub"]};font-size:12px;margin:6px 0 6px 34px">{how}</div><div style="line-height:1.45;margin-left:34px">{detail}</div>',"margin-bottom:12px;")
dup_l = (case10(1,"The exact same email again","Same Message-ID, which every email carries","Skipped","i","Nothing is added. A note says “Already filed in Northwind on Mar 4”, with Open and Add anyway.")
  + case10(2,"The same email from another mailbox, or forwarded","Different Message-ID; sender, time, subject and body match","Looks like a copy","a","Held for you side by side: keep one, keep both or replace. Keep one is the default.")
  + case10(3,"A reply in the same thread","New Message-ID, quoting the earlier email","Filed as new","o","Joins the thread under the same project. The quoted text is not counted twice in summaries or search."))
dup_r = panelT(L,"HOW IT TELLS",kvT(L,(("Message-ID","exact match"),("Fingerprint","sender, time, body"),("Thread headers","In-Reply-To"),("Attachments","name and size"))),"margin-bottom:12px;") + panelT(L,"EXAMPLE",f'<div style="background:{L["chip"]["a"][0]};border-radius:8px;padding:10px;line-height:1.4"><b style="color:{L["chip"]["a"][1]}">Looks like a copy</b><div style="font-size:12px;margin:4px 0 8px">“Fwd: bridge details” matches an email filed Mar 1.</div><div style="display:flex;gap:6px">{btnT(L,"Keep one",True)}{btnT(L,"Keep both")}</div></div>',"margin-bottom:12px;") + f'<div style="color:{L["sub"]};font-size:12px;line-height:1.45">Skipped emails are listed in Import history, so nothing disappears silently.</div>'
add("Email-duplicates.dc.html","Dropping the same email twice",screen(L,"Northwind",hdr9(L,"Email")+two(dup_l,dup_r,270)),0,0)

# --- settings: markdown export
def setside10(a):
    items = ("General","Recording","Calendar","Accounts","Projects","Export")
    return f'<div style="width:190px;flex:none;background:{L["side"]};border-right:1px solid {L["line"]};padding:14px 10px;box-sizing:border-box;display:flex;flex-direction:column;gap:2px">' + "".join(f'<div style="padding:7px 10px;border-radius:8px;background:{L["panel"] if t==a else "transparent"};{"box-shadow:0 1px 3px rgba(0,0,0,.08);" if t==a else ""}color:{L["acc"] if t==a else L["ink"]};font-weight:{600 if t==a else 400}">{t}</div>' for t in items) + '</div>'
def tg10(t, d, on=True, first=False): return row10(L,t,subt(L,d),"",None,first,"",tog10(L,on))
tree10 = (f'<div style="{MONO}font-size:12px;line-height:1.6">' + "".join(f'<div style="padding-left:{d*16}px">{t}</div>' for d,t in ((0,"TeamsWatcher/"),(1,"Northwind/"),(2,"2026-03-04 Cutover review.md"),(2,"Decisions.md"),(2,"Commitments.md"),(2,"Resources.md"),(1,"Contoso/"),(1,"People/"),(2,"Priya.md"),(1,"Weekly Digest/"))) + '</div>')
exp10 = (titleT(L,"Export","Keep a plain-text copy that any editor, such as Obsidian, can open")
  + two(panelT(L,"SYNC TO A MARKDOWN FOLDER",f'<div style="display:flex;gap:8px;align-items:center;margin-bottom:8px"><div style="flex:1;border:1px solid {L["line"]};border-radius:8px;padding:6px 10px;{MONO}font-size:12px">~/Documents/TeamsWatcher</div>{btnT(L,"Choose…")}</div>' + tg10("Keep it up to date","rewrites a file when its summary changes",True,True) + tg10("Use [[links]] for people and resources","so Obsidian can draw a graph") + tg10("Include transcripts","adds the full text under each summary",False) + tg10("Include audio","never by default",False) + f'<div style="display:flex;gap:8px;margin-top:10px;align-items:center">{btnT(L,"Sync now",True)}<span style="color:{L["sub"]};font-size:12px">Last synced 2 minutes ago · 148 files</span></div>'), panelT(L,"WHAT YOU GET",tree10), 280))
add("Markdown-export.dc.html","Settings: Markdown export",winT(L, setside10("Export") + mainT(L, exp10)),0,0)

# ---------- pages: one per area of the app, plus an archive ----------
PAGES = [
 ("home", "Home and commitments", "Home, I owe, owed to me, today and quick add", [
   "B-home-light.dc.html","Day-today.dc.html","B-owe-light.dc.html",
   "Waiting-on-cards.dc.html",
   "Commit-detail.dc.html","Commit-quick-add.dc.html","Search.dc.html"]),
 ("projects", "Projects", "A project page and its project management tools", [
   "B-proj-light.dc.html","PM-update.dc.html",
   "PM-milestones.dc.html","PM-risks.dc.html","PM-stakeholders.dc.html",
   "PM-blocked.dc.html","PM-decisions.dc.html","Main.dc.html"]),
 ("meetings", "Meetings and people", "Before, during and after a call, and the people in it", [
   "Day-brief.dc.html","Live-call.dc.html","Day-ask.dc.html","Day-person.dc.html"]),
 ("email", "Email and Outlook", "Email as a source of commitments, reminders and notifications", [
   "Day-project-email.dc.html","Day-notifications.dc.html","Email-duplicates.dc.html"]),
 ("settings", "Settings", "Settings pages", ["Markdown-export.dc.html"]),
 ("design", "Design system", "Direction B: light by default, dark kept as an option", ["B-tokens.dc.html","B-components.dc.html"]),
 ("archive", "Archive", "Parked ideas and earlier looks, kept for reference", [
   "Commit-home.dc.html","Commit-i-owe.dc.html","Waiting-on.dc.html",
   "Tasks-list.dc.html","Tasks-board.dc.html","Tasks-cards.dc.html",
   "Project-health.dc.html","Project-health-cards.dc.html","Backlinks.dc.html",
   "Snippet-placeholders.dc.html","Relationship-cadence.dc.html","Resurfacing.dc.html",
   "Automation.dc.html","Email-import-summary.dc.html","Email-review.dc.html",
   "Punch-editorial.dc.html","Punch-dark.dc.html","Punch-colour.dc.html",
   "B-home-dark.dc.html","B-owe-dark.dc.html","B-proj-dark.dc.html"]),
]
_seen = [f for p in PAGES for f in p[3]]
assert sorted(_seen) == sorted(boards), (set(boards) ^ set(_seen))
canvas["pages"] = [{"id": i, "name": n} for i, n, _, _ in PAGES]
canvas["launch"] = {"view": "canvas", "page": "home"}
canvas["notes"] = {}
canvas["order"] = _seen
for pid, name, sub, fs in PAGES:
    y = 0
    for r in range(0, len(fs), 3):
        row = fs[r:r+3]
        for c, f in enumerate(row):
            boards[f].update(page=pid, x=c*1160, y=y)
        y += max(boards[f]["h"] for f in row) + 120
    canvas["notes"]["title_" + pid] = {"x": 0, "y": -260, "text": name + ": " + sub, "kind": "title1", "maxW": 3400, "page": pid}
canvas["boards"] = boards
for n,c in files.items(): open(os.path.join(OUT,n),"w").write(c)
open(os.path.join(OUT,"canvas.json"),"w").write(json.dumps(canvas,indent=1))
print(list(files))
