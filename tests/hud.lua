-- The HUD pieces on their own: access readings, the panel, the warning toast, the Home page and
-- the Tasks window, against a small PrettyUI mock. main.lua's wiring is covered in lifecycle.lua.
local function eq(a,b,why) if a~=b then error((why and why..': ' or '')..tostring(a)..' ~= '..tostring(b),2) end end
local windows,views,logs={}, {}, {}
local function component(parent,opts)
  opts=opts or {}
  local c={width=opts.width or 100,height=opts.height or 24,x=opts.x or 0,y=opts.y or 0,content=opts.text or '',children={},options=opts}
  function c:SetPos(x,y) self.x=x; self.y=y end
  function c:SetSize(w,h) self.width=w; self.height=h end
  function c:Destroy() self.destroyed=true end
  if parent then parent.children[#parent.children+1]=c end
  return c
end
local function host(parent,opts,list)
  local h=component(nil,opts); h.parent=parent; h.root=component(nil,opts); h.closeButton={}; h.title=opts.title
  function h:SetTitle(t) self.title=t end
  function h:AddText(v) return component(self,type(v)=='string' and {text=v} or v) end
  function h:AddTitle(t) return self:AddText(t) end
  function h:AddSimpleButton(text,action,o) local b=component(self,{text=text}); b.action=action; b.options=o or {}; return b end
  list[#list+1]=h
  return h
end
local layer=component(nil,{width=1400,height=900})
local uiReady=true
ui={Interfaces={GetComponent=function() return uiReady and layer or nil end}}
id={Component={TOPLEVEL_V2__PLUGIN_BUILD_LAYER_TOP=1}}
prettyui={Window={new=function(p,o) return host(p,o,windows) end},SimpleView={new=function(p,o) return host(p,o,views) end},
  SimpleButton={new=function(p,text,action,o) local b=component(p,o); b.content=text; b.action=action; return b end}}
log=function(line) logs[#logs+1]=line end
local values={}
local store={get=function(_,k,_,d) if values[k]==nil then return d end return values[k] end,
  set=function(_,k,_,v) values[k]=v; return true end}
local get=function(...) return store:get(...) end
local function find(w,label) for _,c in ipairs(w.children) do if c.content==label then return c end end end

-- Access: the chunk-name cache and the instant border flip from `nearby`.
local access=require('access')
local names=access.names()
local status={state='unlocked',chunkId='12850',chunkName='Lumbridge<b>',unlockedChunkCount=7,pickableCount=3,
  nearby={[12850]='unlocked',[12851]='locked',[12594]='available',[13106]='partner',[12849]='unknown'},
  partners={{name='Pat',chunkId='12339',chunkName='Varrock'}},pendingRoll={{chunkId='12593',chunkName='Draynor'}}}
names:remember(status)
eq(names:get(12850),'Lumbridgeb'); eq(names:get('12339'),'Varrock'); eq(names:get(12593),'Draynor')
names:remember({v=1,chunkId='12851',chunkName='Al Kharid'}) -- a task reply that names its chunk
eq(names:get(12851),'Al Kharid')
local r=access.resolve({chunk=12850,floor=0},status,names); eq(r.state,'unlocked'); eq(r.source,'status')
-- One step east: the status still names 12850, but `nearby` already knows 12851.
r=access.resolve({chunk=12851,floor=0},status,names); eq(r.state,'locked'); eq(r.source,'nearby'); eq(r.name,'Al Kharid')
eq(access.resolve({chunk=13106,floor=0},status,names).state,'unlocked','a partner chunk reads as unlocked')
eq(access.resolve({chunk=12594,floor=0},status,names).state,'available')
-- A long teleport outside the 5x5 block: not known until the next status.
r=access.resolve({chunk=9999,floor=0},status,names); eq(r.state,nil); eq(r.name,nil)
-- A fresh status for the chunk wins over a stale `nearby` row.
eq(access.resolve({chunk=12851,floor=0},{state='unlocked',chunkId='12851'},names).state,'unlocked')
eq(access.resolve(nil,status,names),nil)

-- Summary: the same words, colours and priorities everywhere.
local function summary(position,st,extra)
  local info={position=position,status=st,names=names,get=get,showPartner=true,reason='Waiting for location'}
  for k,v in pairs(extra or {}) do info[k]=v end
  return access.summary(info)
end
local v=summary({chunk=12850,floor=0},status)
eq(v.headline,'Lumbridgeb · Unlocked'); eq(v.counts,'7 unlocked · 3 rollable'); eq(v.colour,0x75D87AFF)
-- A waiting roll comes first and the healthy connection says nothing.
eq(v.context,'Roll waiting: Draynor; Pat: Varrock'); eq(v.collapsed,'Lumbridgeb · Unlocked · Roll')
v=summary({chunk=12851,floor=1},status)
eq(v.headline,'Al Kharid (floor 1) · Locked'); eq(v.colour,0xFF3B30FF,'classic locked red')
v=summary({chunk=12594,floor=0},status)
eq(v.headline,'Chunk 12594 · Locked · rollable next'); eq(v.colour,0xFFB020FF,'classic rollable amber')
values.shadeColours='colourblind'
eq(summary({chunk=12851,floor=0},status).colour,0x2F80FFFF,'colour-blind palette matches the world shading')
eq(summary({chunk=12594,floor=0},status).colour,0xFF9F1CFF)
values.shadeColours='custom'; values.shadeRgbLocked='#101010'; values.shadeRgbRollable='#FFFFFF'
local dark=summary({chunk=12851,floor=0},status).colour
assert(dark~=0x101010FF and dark==require('settings').readable(0x101010)*256+0xFF,'dark custom colours are lifted to stay readable')
values.shadeColours,values.shadeRgbLocked,values.shadeRgbRollable=nil,nil,nil
eq(summary({chunk=12849,floor=0},status).headline,'Chunk 12849 · Not on map')
eq(summary({chunk=9999,floor=0},status).headline,'Chunk 9999 · Checking…')
eq(summary({chunk=9999,floor=0},nil).headline,'Chunk 9999','no state word without a status')
v=summary({chunk=12850,floor=0},status,{problem="Can't reach the picker; retrying"})
eq(v.context,"Roll waiting: Draynor; Can't reach the picker; retrying; Pat: Varrock"); eq(v.collapsed,'Lumbridgeb · Unlocked · Roll · !')
v=summary({chunk=12850,floor=0},nil,{activity='Connecting…'}); eq(v.context,'Connecting…'); eq(v.collapsed,'Lumbridgeb','activity is never flagged')
-- Four partners never push a waiting roll out of the line.
local crowded={state='locked',chunkId='1',partners={{name='A',chunkId='2'},{name='B'},{name='C'},{name='D'}},
  pendingRoll={{chunkId='3'},{chunkId='4',chunkName='Four'}}}
v=summary({chunk=1,floor=0},crowded)
eq(v.context,'Roll waiting: Chunk 3 or Four; A: Chunk 2; B: no recent report; C: no recent report; D: no recent report')
eq(summary({chunk=1,floor=0},crowded,{showPartner=false}).context,'Roll waiting: Chunk 3 or Four')
-- Instances: a mapped one says why shading is hidden; an unmapped one hides the location.
eq(summary({chunk=12850,floor=0,instance=true},{state='unlocked',chunkId='12850'}).context,'In an instance: chunk shading is hidden here')
v=summary(nil,nil,{reason=require('location').HIDDEN})
eq(v.headline,'Instance (location hidden)'); eq(v.context,'Shading and Here tasks wait until you leave the instance')

-- Warning toast: only unlocked -> locked, newest replaces, palette colours.
local warning=require('warning').new(store)
local function toasts() local n,last=0,nil; for _,w in ipairs(windows) do if w.title=='Locked chunk' or w.title=='Roll waiting' then n=n+1; last=w end end; return n,last end
local function at(chunk) return access.resolve({chunk=chunk,floor=0},status,names) end
warning:update(at(12851),0); eq(toasts(),0,'logging in inside a locked chunk stays quiet')
warning:update(at(12594),1); eq(toasts(),0,'locked to locked stays quiet')
warning:update(at(9999),2); warning:update(at(12850),3); eq(toasts(),0)
warning:update(at(12851),4)
local n,t=toasts(); eq(n,1); eq(t.title,'Locked chunk'); eq(t.children[1].content,'Al Kharid is locked'); eq(t.children[1].rgba,0xFF3B30FF)
assert(t.options.y==28 and t.options.height<=60 and t.options.x==(1400-360)//2,'top-centre and compact')
warning:update(at(12851),5); eq(toasts(),1,'standing inside stays quiet')
warning:update(at(12850),6); warning:update(at(12594),6.5)
local n2,t2=toasts(); eq(n2,2); assert(t.destroyed and not t2.destroyed,'the newer toast replaces the old one at once')
eq(t2.children[1].content,'Chunk 12594 is locked · rollable next'); eq(t2.children[1].rgba,0xFFB020FF)
warning:update(at(12594),12); assert(t2.destroyed,'a toast closes after five seconds')
-- No UI layer yet: not counted as shown, and tried again once the layer is back.
warning:update(at(12850),13); uiReady=false; warning:update(at(12851),14); eq(toasts(),2)
uiReady=true; warning:update(at(12851),15); eq(toasts(),3,'retried once the UI is back')
-- A world hop resets: the first reading after it is only remembered.
warning:update(at(12850),16); warning:reset(); warning:update(at(12851),17); eq(toasts(),3)
values.warnLocked=false; warning:update(at(12850),18); warning:update(at(12851),19); eq(toasts(),3,'the setting turns it off'); values.warnLocked=nil
-- Roll toasts: once per roll, retried when the UI isn't there, kept across a world hop.
uiReady=false; warning:roll(status,20); eq(toasts(),3); uiReady=true
warning:roll(status,21); n,t=toasts(); eq(n,4); eq(t.title,'Roll waiting'); eq(t.children[1].content,'Choose Draynor in the picker')
warning:roll(status,22); warning:reset(); warning:roll(status,23); eq(toasts(),4,'the same roll never repeats')

-- Panel: compact layout, top-left, palette colour, clamped in place on a resize.
local panelModule=require('panel')
local opened={}
values.panelW,values.panelH=330,270 -- the old layout's saved size
local panel=panelModule.new(store,{openTasks=function() opened.tasks=true end,openSettings=function() opened.settings=true end})
panel:build(); local pw=windows[#windows]
eq(pw.options.x,16); eq(pw.options.y,40); eq(pw.options.width,panelModule.WIDTH); eq(pw.options.height,panelModule.HEIGHT)
eq(values.panelLayout,panelModule.LAYOUT,'old saved sizes are replaced once')
local tasksButton,settingsButton=find(pw,'Tasks'),find(pw,'Settings')
assert(tasksButton and settingsButton and settingsButton.options.inline,'Tasks and Settings share one row')
assert(not find(pw,'Sync now'),'Sync now moved to Home and Settings')
tasksButton.action(); settingsButton.action(); assert(opened.tasks and opened.settings)
panel:render(summary({chunk=12851,floor=0},status))
eq(pw.children[1].content,'Al Kharid · Locked'); eq(pw.children[1].rgba,0xFF3B30FF); eq(pw.children[2].content,'7 unlocked · 3 rollable')
eq(pw.children[3].content,'Roll waiting: Draynor; Pat: Varrock')
local x,y,w=panel:geometry(); assert(x==16 and y==40 and w==panelModule.WIDTH)
-- A smaller client window: moved in place, never torn down.
pw.root:SetPos(1300,850); layer=component(nil,{width=800,height=600})
panel:clamp(); assert(not pw.destroyed and pw.root.x==800-pw.root.width and pw.root.y==600-pw.root.height)
eq(values.panelX,pw.root.x); eq(values.panelY,pw.root.y)
-- An unreadable root is rebuilt instead.
pw.root.x=nil; panel:clamp(); assert(pw.destroyed and windows[#windows]~=pw)
pw=windows[#windows]
-- Collapsed title: chunk and state, plus Roll or ! when something waits.
pw.root.children[1].action(); panel:render(summary({chunk=12851,floor=0},status,{problem='x'})); pw=windows[#windows]
eq(pw.title,'Al Kharid · Locked · Roll · !'); eq(pw.options.height,panelModule.COLLAPSED_H)
pw.root.children[1].action(); panel:render(summary({chunk=12851,floor=0},status)); panel:destroy()
layer=component(nil,{width=1400,height=900})

-- Home and Diagnostics: the lines are only read while Diagnostics is the mounted view.
local lineReads=0
local diagnostics=require('diagnostics').new(function() lineReads=lineReads+1; return {'one','two'} end)
local actions={}
local home=require('home').new({panelShown=function() return values.showPanel~=false end,
  togglePanel=function() values.showPanel=values.showPanel==false end,
  openTasks=function() actions.tasks=true end,openSettings=function() actions.settings=true end,
  syncNow=function() actions.sync=true end},diagnostics)
home:mount(layer); local hv=views[#views]
eq(hv.children[1].content,'Chunk Picker')
for _,label in ipairs({'Hide panel','Tasks','Settings','Sync now','Diagnostics'}) do assert(find(hv,label),label) end
local s=summary({chunk=12850,floor=0},status)
for i=1,20 do home:refresh(s,i) end
eq(lineReads,0,'Home never reads the diagnostic lines')
eq(hv.children[2].content,'Lumbridgeb · Unlocked'); eq(hv.children[3].content,'7 unlocked · 3 rollable'); eq(hv.children[4].content,'Roll waiting: Draynor; Pat: Varrock')
find(hv,'Tasks').action(); find(hv,'Settings').action(); find(hv,'Sync now').action()
assert(actions.tasks and actions.settings and actions.sync)
find(hv,'Hide panel').action(); home:refresh(s,21); assert(hv.destroyed and find(views[#views],'Show panel'),'the label follows the panel')
find(views[#views],'Diagnostics').action(); home:refresh(s,22); local dv=views[#views]
eq(dv.children[1].content,'Diagnostics'); eq(lineReads,1); assert(find(dv,'Back') and find(dv,'Print to console'))
assert(not find(dv,'Copy to console'))
home:refresh(s,22.5); home:refresh(s,23); eq(lineReads,1,'at most every two seconds'); home:refresh(s,24); eq(lineReads,2)
find(dv,'Print to console').action(); eq(#logs,2)
find(dv,'Back').action(); home:refresh(s,25); local back=views[#views]
assert(dv.destroyed and find(back,'Diagnostics')); local reads=lineReads
for i=26,60 do home:refresh(s,i) end; eq(lineReads,reads,'Back stops the diagnostic reads')
-- Reopening the ribbon always starts on Home.
find(back,'Diagnostics').action(); home:refresh(s,61); home:mount(layer); reads=lineReads
for i=62,80 do home:refresh(s,i) end; eq(lineReads,reads); home:destroy()

-- Tasks window: view and pager rows, level first, instant redraw, "Here" after a crossing.
local tasks=require('tasks')
eq(tasks.row({label='Mine coal',category='Mining',level=45}),'[45] Mining · Mine coal')
eq(tasks.row({label='Visit Nardah',category=''}),'Visit Nardah')
values.tasksWindow=true; values.panelX=nil; values.panelY=nil
local tw=tasks.new(store,{anchor=function() return 16,40,300 end}); tw:build(); local win=windows[#windows]
eq(win.options.x,16+300+tasks.GAP,'opens beside the panel'); eq(win.options.y,40)
assert(find(win,'• Here') and find(win,'All') and find(win,'Completed') and not find(win,'Done'))
assert(not find(win,'Prev') and not find(win,'Next'),'no pager before there are pages')
local list={ready=true,hereKnown=true,chunkId='12850',here={},all={},hereCount=0,allCount=30,done=nil}
for i=1,30 do list.all[i]={label='Task '..i,category='Skills',level=i} end
list.here={{label='Mine copper',category='Skills',level=5}}; list.hereCount=1
tw:render(list,nil,'12850')
local head,statusLine=win.children[4],win.children[5]
eq(head.content,'Here: 1 task'); eq(statusLine.content,''); eq(win.children[6].content,'[5] Skills · Mine copper')
-- A border crossing: the old chunk's rows go at once.
tw:render(list,nil,'12851'); eq(head.content,tasks.CHECKING); eq(win.children[6].content,'')
-- Clicks mark the window dirty; the next tick's render applies them (and rebuilds for a new view).
find(win,'All').action(); assert(tw.dirty and tw.rebuild); tw:render(list,nil,'12851')
assert(win.destroyed); win=windows[#windows]; assert(find(win,'• All'))
eq(win.title,'Chunk tasks: all active')
-- More than one page: the pager appears on the next tick.
assert(tw.dirty and tw.rebuild); tw:render(list,nil,'12851'); win=windows[#windows]
assert(find(win,'Prev') and find(win,'Next'))
local rows=#tw.lines
head,statusLine=win.children[6],win.children[7]
eq(head.content,'All active: 30 · 1 / '..math.ceil(30/rows)); eq(win.children[8].content,'[1] Skills · Task 1')
find(win,'Prev').action(); assert(not tw.dirty,'Prev on the first page does nothing')
find(win,'Next').action(); assert(tw.dirty); tw:render(list,nil,'12851'); assert(not win.destroyed,'paging never rebuilds')
eq(win.children[8].content,'['..(rows+1)..'] Skills · Task '..(rows+1))
for _=1,10 do find(win,'Next').action(); tw:render(list,nil,'12851') end
find(win,'Next').action(); assert(not tw.dirty,'Next on the last page does nothing')
-- Status notes get their own line.
list.stale=true; tw:render(list,'picker asked to slow down','12851')
eq(statusLine.content,'saved before your last change · picker asked to slow down')
-- A new view rebuilds at once; with one page the pager goes on the tick after.
find(win,'Completed').action(); tw:render(list,nil,'12851'); tw:render(list,nil,'12851'); win=windows[#windows]
assert(find(win,'• Completed') and not find(win,'Prev'),'one page: no pager')
eq(win.title,'Chunk tasks: completed'); eq(win.children[4].content,'Recent completed tasks are not provided by this picker.')
-- A smaller client window moves it in place; an unreadable root is rebuilt on the next tick.
win.root:SetPos(1200,800); layer=component(nil,{width=900,height=700}); tw:clamp()
assert(not win.destroyed and win.root.x==900-win.root.width and values.tasksX==win.root.x)
win.root.x=nil; tw:tick(); assert(win.destroyed and windows[#windows]~=win,'a broken root heals')
tw:destroy()
print('hud tests passed')
