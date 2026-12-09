-- Exercise the entry point against a small game/PrettyUI mock; never starts a client.
local values, handlers, logs, windows, views, requests = {}, {}, {}, {}, {}, {}
local allowed=false
local who,valid='Alpha',true -- the logged-in character's display name, and whether the entity is valid
-- broken['get:keyOwner'] (or set:, delete:) makes that storage call throw; a function decides per call.
local broken,lost={},{}
local function db(op,k) local b=broken[op..':'..k]; if b==true or type(b)=='function' and b() then error('storage unavailable') end end
-- Throws on the calls listed (1-based), counting from now.
local function nth(...) local fails,n={},0; for _,i in ipairs({...}) do fails[i]=true end; return function() n=n+1; return fails[n] end end
PersistentDB={CheckExists=function(_,k) db('get',k); return values[k]~=nil end,Delete=function(_,k) db('delete',k); values[k]=nil end}
for _,kind in ipairs({'Bool','Int','String'}) do
  PersistentDB['Get'..kind]=function(_,k) db('get',k); return values[k] end
  -- lost[k]: the write reports success but stores nothing. Like the game, strings stop at a NUL.
  PersistentDB['Set'..kind]=function(_,k,v) db('set',k)
    if kind=='String' and type(v)=='string' then v=v:match('^[^\0]*') end
    if not lost[k] then values[k]=v end; return true end
end
Event=setmetatable({},{__index=function(t,k)
  local event={Subscribe=function(ref,fn) handlers[k]={ref=ref,fn=fn} end,Unsubscribe=function(ref)
    assert(handlers[k].ref==ref); handlers[k]=nil
  end}; rawset(t,k,event); return event
end})
local function emit(name,event) assert(handlers[name],name); handlers[name].fn(event or {}) end
local function component(parent,opts)
  opts=opts or {}
  local c={width=opts.width or 100,height=opts.height or 24,x=opts.x or 0,y=opts.y or 0,content=opts.text or '',children={}}
  function c:SetPos(x,y) self.x=x; self.y=y end
  function c:SetSize(w,h) self.width=w; self.height=h end
  function c:Destroy() self.destroyed=true end
  function c:SetText(text) self.content=text end
  function c:GetText() return self.content end
  if parent then parent.children[#parent.children+1]=c end
  return c
end
local function host(parent,opts,isWindow)
  local h=component(nil,opts); h.parent=parent; h.root=component(nil,opts); h.closeButton={}
  h.title=opts.title; h.options=opts
  function h:SetTitle(t) self.title=t end
  function h:AddText(v) return component(self,type(v)=='string' and {text=v} or v) end
  function h:AddTitle(t) return self:AddText(t) end
  function h:AddSimpleButton(text,action,o) local b=component(self,{text=text}); b.action=action; b.options=o; return b end
  -- Tab pages share the view's children so tests can find controls the same way.
  function h:AddTabs(tabs) self.tabs=tabs; return {GetPage=function() return self end} end
  function h:AddColourPicker(o)
    local p=component(self,o); p.options=o; p.value=o.value
    function p:SetValue(v) self.value=v end
    self.picker=p; return p
  end
  function h:AddTextField(o) local c=component(self,o); c.placeholder=o.placeholder; return c end
  function h:AddComboBox(o) local b=component(self,o); b.options=o; return b end
  function h:AddCheckboxButton(choices,o)
    self.checkboxes={choices=choices,options=o}
    self.groups=self.groups or {}; self.groups[#self.groups+1]=self.checkboxes
  end
  if isWindow then windows[#windows+1]=h else views[#views+1]=h end
  return h
end
local root=component(nil,{width=1400,height=900})
ui={Interfaces={GetComponent=function() return root end},TextContentVisibilityMode={VISIBLE=0}}
id={Component={TOPLEVEL_V2__PLUGIN_BUILD_LAYER_TOP=1},Quest={}}
prettyui={Window={new=function(p,o) return host(p,o,true) end},SimpleView={new=function(p,o) return host(p,o,false) end},
  SimpleButton={new=function(p,text,action,o) local b=component(p,o); b.action=action; return b end}}
PluginPermissions={httpAccess=1}
local chat={}; Chat={AddMessage=function(m) chat[#chat+1]=m end}
Plugin={urls={home={},scratch={}},HasPermission=function(p) assert(p==1); return allowed end}
log=function(line) logs[#logs+1]=line end
GameState={GAME=30}
-- The player's map square; tests move it to cross chunk borders.
local sq={x=53,z=45}
Player={IsAvailable=function() return true end,GetEntity=function() return {displayName=who,isValid=valid,coordGrid={mapSquareX=sq.x,mapSquareZ=sq.z,level=0}} end,
  GetLevelUncapped=function(s) assert(type(s)=='number'); return 10 end,GetXPUncapped=function(s) assert(type(s)=='number'); return 1000 end}
-- Beta shape: named numeric constants; FromID returns text the Player calls reject.
SkillType={FromID=function(n) return 'skill'..n end}
for n,name in ipairs({'ATTACK','DEFENCE','STRENGTH','HITPOINTS','RANGED','PRAYER','MAGIC','COOKING','WOODCUTTING',
  'FLETCHING','FISHING','FIREMAKING','CRAFTING','SMITHING','MINING','HERBLORE','AGILITY','THIEVING','SLAYER','FARMING',
  'RUNECRAFTING','HUNTER','CONSTRUCTION','SUMMONING','DUNGEONEERING','DIVINATION','INVENTION','ARCHAEOLOGY','NECROMANCY'}) do
  SkillType[name]=n-1
end
QuestType={NORMAL=0}
config={Quest={Q={id=1,type=0,name='Mock quest',hasStartedQuest=false,hasFinishedQuest=true,masterQuestVars={}}},
  Achievement={A={id=11,name='Mock achievement',category=3,subCategory=-1,progress=-2},B={id=12,name='Half done',category=3,subCategory=-1,progress=500}}}
World={IsRegion=function() return false end,GetGroundHeight=function() return 1500,true end}
local shapes={}
Vector3={new=function(x,y,z) return {x=x,y=y,z=z} end}
ShapeData={new=function() return {} end}
ShapeList={GetInstance=function(n) return shapes[n] end,CreateInstance=function(n)
  local i={isValid=true,visible=true,SetShapeData=function(self,d) self.data=d; return true end}; shapes[n]=i; return i
end,DestroyInstance=function(i) i.isValid=false; for k,v in pairs(shapes) do if v==i then shapes[k]=nil end end; return true end}
HTTPRequest={new=function(_,path)
  local r={path=path,AddHeader=function() end,Cancel=function(self) self.cancelled=true end,
    Get=function(self,cb) self.callback=cb end,Post=function(self,body,cb) self.body=body; self.callback=cb end}
  requests[#requests+1]=r; return r
end}
require('main')
assert(#logs==0,'a quiet console at start: '..table.concat(logs,' | ')); assert(#windows>=1)
local function panelWindow()
  for i=#windows,1,-1 do local t=windows[i].title or ''; if t=='Chunk Picker' or t:find(' · ') or t:find('^Chunk %d') then return windows[i] end end
end
local panelCount=0; for _,x in ipairs(windows) do if x.title=='Chunk Picker' then panelCount=panelCount+1 end end
assert(panelCount==1,'loading while logged in builds the panel once')
emit('ServerLogic'); local w=windows[#windows]
assert(w.options.x==16 and w.options.y==40,'the panel opens top-left')
assert(w.children[1].content=='Chunk 13613',w.children[1].content); assert(w.children[3].content:find('Allow web access'))
assert(#requests==0)
w.root:SetPos(400,75); emit('Logic'); assert(values.panelX==400 and values.panelY==75)
w.root.children[1].action(); emit('Logic'); w=windows[#windows]
assert(values.collapsed==true); assert(w.options.height==37); assert(w.title:find('13613'))
w.root.children[1].action(); emit('Logic'); assert(values.collapsed==false)
emit('SettingsLayerReady',{component=root}); local firstHub=views[#views]
-- The hub page rebuilds itself when a key becomes bound or unbound, so tests always reach its
-- newest view (and the controls on it) through these.
local function hubView()
  for i=#views,1,-1 do for _,c in ipairs(views[i].children) do if c.content=='Open in a bigger window' then return views[i] end end end
end
local settings=setmetatable({},{__index=function(_,k) return hubView()[k] end})
local function control(match)
  local function find() for _,c in ipairs(hubView().children) do if match(c) then return c end end end
  return setmetatable({},{__index=function(_,k) local c=find(); return c and c[k] end,
    __newindex=function(_,k,v) find()[k]=v end})
end
local save=control(function(c) return c.content=='Save & connect' end)
local test=control(function(c) return c.content=='Test connection' end)
local forget=control(function(c) return c.content=='Forget key' end)
local key=control(function(c) return c.placeholder and c.placeholder:find('key') end)
assert(hubView()==firstHub and save.action and test.action and forget.action and key.placeholder)
for _,c in ipairs(settings.children) do if c.content=='home' then c.action() end end; assert(values.server=='home')
local idMod = require('identity')
local idStore = require('store').new(PersistentDB)
local function savedKey(server)
  local ok, k
  if server then ok, k = idMod.read(idStore, idMod.parked(server)) else ok, k = idMod.read(idStore) end
  return ok and k or nil
end
local function savedOwner(server)
  local ok, _, o
  if server then ok, _, o = idMod.read(idStore, idMod.parked(server)) else ok, _, o = idMod.read(idStore) end
  return ok and o or nil
end
for _,c in ipairs(settings.children) do if c.content=='scratch' then c.action() end end; assert(values.server=='scratch')save.action(); assert(values.personalKey==nil) -- an empty paste never clears a saved key
key.content='synthetic'; save.action(); assert(savedKey()=='synthetic'); assert(key.content=='')
local function keyStatus() for _,c in ipairs(settings.children) do if (c.content or ''):find('^Personal key:') then return c.content end end end
assert(keyStatus()=='Personal key: saved, ends etic', keyStatus()) -- the status line follows a Save
assert(savedOwner()=='Alpha') -- saved on this character
-- Each server button brings back that server's own key, or none.
local function pick(name) for _,c in ipairs(settings.children) do if c.content==name and c.action then c.action() end end end
local function said(text) for _,c in ipairs(settings.children) do if (c.content or ''):find(text,1,true) then return true end end end
pick('home'); assert(values.server=='home' and values.personalKey==nil and keyStatus()=='Personal key: not saved', keyStatus())
assert(said('No key saved for home yet'))
key.content='homekey'; save.action(); assert(savedKey()=='homekey' and savedOwner()=='Alpha')
pick('scratch'); assert(savedKey()=='synthetic' and savedOwner()=='Alpha' and keyStatus()=='Personal key: saved, ends etic', keyStatus())
assert(said('Using the key saved for scratch') and savedKey('home')=='homekey')
allowed=true; emit('OptionalPermissionChanged',{permissionName='httpAccess',enabled=true})
-- A saved key before the first answer: calm wording, not "Not connected".
assert(panelWindow().children[3].content=='Connecting…',panelWindow().children[3].content)
test.action(); assert(#requests==1 and requests[1].path=='/api/plugin/v1/status')
requests[1].callback({responseCode=200,data='{"state":"unknown"}'})
for i=1,100 do emit('Draw',{timeDeltaSecs=0.02}) end
emit('ServerLogic'); emit('Draw',{timeDeltaSecs=1.1}); emit('ServerLogic'); assert(#requests==2)
local req=requests[2]; assert(req.path=='/api/plugin/v1/report')
local body=require('json').decode(req.body); assert(body.position.x==53 and body.world.beta==false) -- live unless the player ticks beta
assert(body.skills.ATTACK and body.quests.finished[1]=='Mock quest')
assert(#body.diagnostics>10 and #body.diagnostics<=80)
for _,line in ipairs(body.diagnostics) do assert(#line<=160 and not line:find('synthetic')) end
local built=false; for _,line in ipairs(body.diagnostics) do if line=='Settings page: built' then built=true end end; assert(built)
local nardah='{"state":"locked","chunkId":"13613","chunkName":"Nardah","unlockedChunkCount":7,"pickableCount":3,'..
  '"partners":[{"name":"Pat<b>","chunkId":"12850","chunkName":"Lumbridge","seenAt":"x"}],'..
  '"pendingRoll":[{"chunkId":"12593","chunkName":"Draynor"},{"chunkId":"12594","chunkName":null}],'..
  '"nearby":[{"chunkId":"13613","state":"locked"},{"chunkId":"13614","state":"unlocked"},{"chunkId":"13612","state":"available"}]}'
req.callback({responseCode=200,data=nardah})
emit('Draw',{timeDeltaSecs=1.1}); emit('Logic'); w=windows[#windows]
assert(w.children[1].content=='Nardah · Locked',w.children[1].content)
assert(w.children[2].content=='7 unlocked · 3 rollable',w.children[2].content)
-- The roll comes before partners, and a healthy connection adds nothing.
assert(w.children[3].content=='Roll waiting: Draynor or Chunk 12594; Patb: Lumbridge',w.children[3].content)
assert(w.children[1].rgba==0xFF3B30FF,'the palette red the world shading uses')
emit('Draw',{timeDeltaSecs=60}); emit('ServerLogic')
local shape=shapes['chunk-picker-shading-1']; assert(shape and shape.visible and #shape.data.positions>0)
local wall=false
for name,s in pairs(shapes) do if name:find('^chunk%-picker%-shading%-%d+$') and s.visible and s.data.tris then wall=true end end
assert(wall) -- Nardah locked beside an unlocked chunk: a wall on their shared edge
-- Toasts: logging in inside a locked chunk stays quiet; a waiting roll shows at once.
local function toasts(title) local n,last=0,nil
  for _,b in ipairs(windows) do if b.title==title then n=n+1; last=b end end; return n,last
end
assert(toasts('Locked chunk')==0,'no locked toast at login')
local _,roll=toasts('Roll waiting')
assert(roll and not roll.destroyed and roll.children[1].content=='Choose Draynor or Chunk 12594 in the picker',roll and roll.children[1].content)
-- Crossing a border flips the panel on the same tick from `nearby`: no "Checking…" while the
-- next report travels, and the status still names Nardah.
sq.z=46; emit('ServerLogic'); w=panelWindow()
assert(w.children[1].content=='Chunk 13614 · Unlocked' and w.children[1].rgba==0x75D87AFF,w.children[1].content)
sq.z=44; emit('ServerLogic'); assert(w.children[1].content=='Chunk 13612 · Locked · rollable next',w.children[1].content)
local _,crossed=toasts('Locked chunk')
assert(crossed and crossed.children[1].content=='Chunk 13612 is locked · rollable next','unlocked -> locked toasts on the same tick')
assert(roll.destroyed,'the newer toast replaces the roll toast')
sq.z=45; emit('ServerLogic'); assert(w.children[1].content=='Nardah · Locked' and toasts('Locked chunk')==1,'locked -> locked stays quiet')
-- A long teleport outside the 5x5 block waits for the picker's answer.
sq.x=60; emit('ServerLogic'); assert(w.children[1].content=='Chunk 15405 · Checking…',w.children[1].content); sq.x=53; emit('ServerLogic')
emit('Draw',{timeDeltaSecs=2}); emit('ServerLogic'); assert(not crossed.destroyed)
emit('Draw',{timeDeltaSecs=4}); emit('ServerLogic'); assert(crossed.destroyed and toasts('Locked chunk')==1) -- no repeat while still inside
emit('Draw',{timeDeltaSecs=6}); emit('ServerLogic'); assert(toasts('Roll waiting')==1) -- once per waiting roll
-- Toasts only: nothing goes to the chatbox.
assert(#chat==0,table.concat(chat,' | '))

settings.checkboxes.options.onChange(nil,nil,'shadeChunks',false); assert(values.shadeChunks==false and not shape.visible)
settings.checkboxes.options.onChange(nil,nil,'shadeChunks',true); assert(shape.visible)
for _,c in ipairs(settings.children) do if c.content=='Thick' then c.action() end end
assert(values.shadeWidth=='thick' and shapes['chunk-picker-shading-1'].lineWidth==6)
assert(#settings.tabs==3)
local function click(label) local hit=false
  for _,c in ipairs(settings.children) do if c.content==label and c.action then c.action(); hit=true; break end end
  assert(hit,label)
end
-- Swatch for the locked fill: switches that fill to a custom colour and redraws.
click('Locked fill'); click('Blue'); assert(values.shadeFillLocked=='custom' and values.shadeRgbFillLocked=='#2F80FF')
assert(settings.picker.value==0x2F80FFFF)
-- The picker edits whichever colour is selected; leaving a preset keeps the other border colour.
click('Rollable border'); settings.picker.options.onChange(settings.picker,0x11223344)
assert(values.shadeColours=='custom' and values.shadeRgbRollable=='#112233' and values.shadeRgbLocked=='#FF3B30')
-- A typed code works too; nonsense leaves everything alone.
local field
for _,c in ipairs(settings.children) do if c.placeholder and c.placeholder:find('Colour code') then field=c end end
field.content='nope'; click('Use code'); assert(values.shadeRgbRollable=='#112233')
field.content='#abcdef'; click('Use code'); assert(values.shadeRgbRollable=='#ABCDEF')
click('Red and amber'); assert(values.shadeColours=='classic')
-- A partner's look code applies; nonsense is refused with a message.
local codeField
for _,c in ipairs(settings.children) do if c.placeholder and c.placeholder:find('Look code') then codeField=c end end
assert(codeField.content:find('^CP1%.ckox'),codeField.content) -- thick width from earlier
codeField.content='nope'; click('Use look code'); assert(values.shadeColours=='classic')
codeField.content='CP1.bnldtmho1.-.-.-.-.-'; click('Use look code'); assert(values.shadeColours=='colourblind' and values.shadeWidth=='normal')
assert(codeField.content=='CP1.bnldtmho1.-.-.-.-.-')
-- UI-only toggles (banners, partner line) never reconnect: a request in flight stays alive and
-- nothing is resent. A send switch does reconnect, which cancels it.
local function checkbox(name)
  for _,g in ipairs(settings.groups) do for _,c in ipairs(g.choices) do if c.value==name then return g end end end
end
-- Test connection asks the picker afresh: a status from before the press never answers it.
local before=#requests; test.action()
assert(#requests==before+1 and requests[#requests].path=='/api/plugin/v1/status' and said('Checking the connection'))
-- A second press shares the check under way, and its reply answers both.
test.action(); assert(#requests==before+1,'one check for both presses')
requests[#requests].callback({responseCode=200,data='{"state":"locked","chunkId":"13613"}'})
assert(said('Connected to picker'))
emit('Draw',{timeDeltaSecs=1.1})
click('Sync now'); emit('ServerLogic'); req=requests[#requests]; assert(req.path=='/api/plugin/v1/report' and not req.cancelled)
local sentBefore=#requests
for _,name in ipairs({'warnLocked','warnRoll','showPartner'}) do
  checkbox(name).options.onChange(nil,nil,name,false); assert(values[name]==false)
  assert(not req.cancelled,name..' reconnected')
  checkbox(name).options.onChange(nil,nil,name,true)
end
emit('Draw',{timeDeltaSecs=0.1}); emit('Logic'); assert(not req.cancelled and #requests==sentBefore,'no resend for UI-only toggles')
checkbox('sendSkills').options.onChange(nil,nil,'sendSkills',true); assert(req.cancelled,'a send switch reconnects')
-- Begin another request before revoking permission, so cancellation is observable.
test.action(); req=requests[#requests]
allowed=false; emit('OptionalPermissionChanged',{permissionName='httpAccess',enabled=false}); assert(req.cancelled)
req.callback({responseCode=200,data='{"state":"unlocked","chunkId":"13613"}'})
forget.action(); assert(values.personalKey==nil and values.keyOwner==nil); assert(keyStatus()=='Personal key: not saved', keyStatus())
assert(savedKey('home')=='homekey') -- Forget leaves the other server's key
-- The ribbon opens on the Home page (no status now, and the forgotten key took the picker's
-- chunk names with it); Diagnostics replaces it on the next tick.
emit('Draw',{timeDeltaSecs=1.1}); emit('Logic')
emit('ContentLayerReady',{component=root}); local homeView=views[#views]
assert(homeView.children[1].content=='Chunk Picker' and homeView.children[2].content=='Chunk 13613',tostring(homeView.children[2].content)..' | '..tostring(homeView.children[1].content))
for _,c in ipairs(homeView.children) do if c.content=='Diagnostics' then c.action() end end
emit('Logic'); assert(homeView.destroyed and views[#views].children[1].content=='Diagnostics')
-- The console stays quiet until the player asks: Print to console prints the diagnostics.
local logged=#logs
for _,c in ipairs(views[#views].children) do if c.content=='Print to console' then c.action() end end
assert(#logs>logged+20,'Print to console prints the diagnostic lines')
local keysLine
for _,c in ipairs(views[#views].children) do
  local text=c.content or ''; assert(not text:find('homekey') and not text:find('synthetic'),'a key value in diagnostics')
  if text:find('^Keys by server:') then keysLine=text end
end
assert(keysLine=='Keys by server: home=set, scratch=not set',keysLine)
-- Hiding the panel from Settings while Home is open relabels Home's button on the next tick.
local function homeLabel(label) for _,c in ipairs(views[#views].children) do if c.content==label then return c end end end
for _,c in ipairs(views[#views].children) do if c.content=='Back' then c.action() end end; emit('Logic')
assert(homeLabel('Hide panel'),'back on Home')
checkbox('showPanel').options.onChange(nil,nil,'showPanel',false); emit('Logic')
assert(homeLabel('Show panel') and not homeLabel('Hide panel'),'the label follows Settings')
checkbox('showPanel').options.onChange(nil,nil,'showPanel',true); emit('Logic'); assert(homeLabel('Hide panel'))
-- A smaller client window moves the panel back on screen in place, without rebuilding it.
local old=panelWindow(); old.root:SetPos(1200,700); root=component(nil,{width=800,height=600}); emit('WindowSizeChanged')
assert(not old.destroyed and panelWindow()==old and old.root.x==800-old.root.width and values.panelX==old.root.x)
-- A world hop or loading screen pauses: the panel stays and says why; GAME carries on.
local function shows(window,text) for _,c in ipairs(window.children) do if (c.content or ''):find(text,1,true) then return true end end end
local hopPanel=panelWindow()
emit('GameStateChanged',{newState=37}); emit('Draw',{timeDeltaSecs=1.1}); emit('Logic')
assert(panelWindow()==hopPanel and not hopPanel.destroyed and shows(hopPanel,'Reconnecting…'))
emit('GameStateChanged',{newState=40}); emit('Draw',{timeDeltaSecs=1.1}); emit('Logic'); assert(shows(hopPanel,'Loading…'))
emit('GameStateChanged',{newState=30}); assert(panelWindow()==hopPanel and not hopPanel.destroyed)
-- The lobby (or login screen) ends the session: the panel goes and comes back with the game.
emit('GameStateChanged',{newState=20}); assert(hopPanel.destroyed)
emit('GameStateChanged',{newState=30}); assert(panelWindow()~=hopPanel and not panelWindow().destroyed)
-- Edge resize: the panel rebuilds at a size that has held for a second, and keeps it.
local panelModule=require('panel')
local pw=panelWindow(); assert(pw.options.resizable and pw.options.width==panelModule.WIDTH and pw.options.height==panelModule.HEIGHT)
pw.root:SetSize(420,300)
emit('Draw',{timeDeltaSecs=1.1}); emit('Logic'); assert(panelWindow()==pw)
emit('Draw',{timeDeltaSecs=1.1}); emit('Logic'); local bigger=panelWindow()
assert(bigger~=pw and pw.destroyed and bigger.options.width==420 and bigger.options.height==300)
assert(values.panelW==420 and values.panelH==300)
-- The hub page can't be resized, so it opens the same tabs in a movable, resizable window.
local function settingsWindow()
  for i=#windows,1,-1 do if windows[i].title=='Chunk Picker settings' then return windows[i] end end
end
assert(not settingsWindow())
click('Open in a bigger window'); local sw=settingsWindow()
assert(sw and sw.options.resizable and values.settingsWindow==true and #sw.tabs==3)
assert(sw.options.width==520 and sw.options.height==600) -- 640 clamped to the 800x600 layer
-- Resizing: rebuilt at the new size once it has held for a second, and remembered.
sw.root:SetSize(700,500)
emit('Draw',{timeDeltaSecs=1.1}); emit('Logic'); assert(settingsWindow()==sw)
emit('Draw',{timeDeltaSecs=1.1}); emit('Logic'); local resized=settingsWindow()
assert(resized~=sw and sw.destroyed and resized.options.width==700 and resized.options.height==500)
assert(values.settingsW==700 and values.settingsH==500)
-- Closing it stays closed after the next tick; reopening uses the remembered size.
resized.options.onClose(); emit('Draw',{timeDeltaSecs=1.1}); emit('Logic')
assert(resized.destroyed and values.settingsWindow==false)
emit('Draw',{timeDeltaSecs=1.1}); emit('Logic'); assert(settingsWindow()==resized)
click('Open in a bigger window'); assert(settingsWindow().options.width==700)
-- No size buttons: the edges resize it.
for _,c in ipairs(settingsWindow().children) do assert(c.content~='Large' and c.content~='Small',c.content) end
settingsWindow().options.onClose(); emit('Draw',{timeDeltaSecs=1.1}); emit('Logic')
-- Tasks: the panel's Tasks button opens a window that reads the picker's saved list.
allowed=true; values.personalKey='synthetic'; values.keyOwner='Alpha'; emit('OptionalPermissionChanged',{permissionName='httpAccess',enabled=true})
local tasks=require('tasks')
local function tasksWindow() for i=#windows,1,-1 do if (windows[i].title or ''):find('^Chunk tasks') then return windows[i] end end end
local function last() return requests[#requests] end
assert(not tasksWindow())
-- The button sits in the body: the title bar beyond the collapse toggle is PrettyUI's drag layer.
assert(#panelWindow().root.children==1, 'only the collapse toggle in the title bar')
local tasksButton; for _,c in ipairs(panelWindow().children) do if c.content=='Tasks' then tasksButton=c end end
tasksButton.action(); assert(values.tasksWindow==true)
local tw=tasksWindow(); assert(tw and not tw.destroyed)
emit('Draw',{timeDeltaSecs=1.1}); emit('ServerLogic')
assert(values.keyOwner=='Alpha')
-- Opening asks straight away, before the position report is due.
assert(last().path=='/api/plugin/v1/tasks')
last().callback({responseCode=200,data='{"v":1,"ready":true,"stale":false,"stateRevision":5,"chunkId":"13613","hereKnown":true,'..
  '"here":[{"id":"a","label":"Mine copper","category":"Skills","level":5}],'..
  '"all":[{"id":"a","label":"Mine copper","category":"Skills","level":5},{"id":"b","label":"Visit Nardah","category":"Extra"}],"hereCount":1,"allCount":2,'..
  '"done":{"here":[],"all":[{"id":"d1","label":"Cook shrimp","category":"Cooking","level":1,"done":true,"doneAt":"2026-11-18T12:00:00Z"}],"hereCount":0,"allCount":1,"hereKnown":true}}'})
-- The report that follows changes the picker's chunk, which asks for the list again.
emit('Draw',{timeDeltaSecs=1.1}); emit('ServerLogic')
assert(last().path=='/api/plugin/v1/report'); last().callback({responseCode=200,data='{"state":"locked","chunkId":"13613","chunkName":"Nardah"}'})
emit('Draw',{timeDeltaSecs=3.1}); emit('ServerLogic'); assert(last().path=='/api/plugin/v1/tasks')
last().callback({responseCode=200,data='{"v":1,"ready":true,"stale":false,"stateRevision":5,"chunkId":"13613","hereKnown":true,'..
  '"here":[{"id":"a","label":"Mine copper","category":"Skills","level":5}],'..
  '"all":[{"id":"a","label":"Mine copper","category":"Skills","level":5},{"id":"b","label":"Visit Nardah","category":"Extra"}],"hereCount":1,"allCount":2,'..
  '"done":{"here":[],"all":[{"id":"d1","label":"Cook shrimp","category":"Cooking","level":1,"done":true,"doneAt":"2026-11-18T12:00:00Z"}],"hereCount":0,"allCount":1,"hereKnown":true}}'})
local reports=#requests
emit('Draw',{timeDeltaSecs=1.1}); emit('Logic'); tw=tasksWindow()
-- View row, count line, status line, then the rows (no pager for one page).
assert(tw.children[1].content=='• Here' and tw.children[2].content=='All' and tw.children[3].content=='Completed')
assert(tw.title=='Chunk tasks: here' and tw.children[4].content=='Here: 1 task',tw.children[4].content)
assert(tw.children[6].content=='[5] Skills · Mine copper' and tw.children[7].content=='')
-- A click redraws on the very next client tick, with no time passing.
tw.children[3].action(); emit('Logic'); tw=tasksWindow()
assert(tw.title=='Chunk tasks: completed' and values.tasksView=='done' and tw.children[3].content=='• Completed')
assert(tw.children[4].content=='Completed (7 days): 1' and tw.children[6].content=='[1] Cooking · Cook shrimp',tw.children[4].content)
tw.children[2].action(); emit('Logic'); tw=tasksWindow()
assert(tw.title=='Chunk tasks: all active' and values.tasksView=='all' and tw.children[7].content=='Extra · Visit Nardah')
-- Edge resize: a taller window shows more rows, a wider one more of each label; both are kept.
assert(tw.options.resizable and #tw.children==5+tasks.ROWS)
tw.root:SetSize(520,tasks.CHROME+20*tasks.ROW)
emit('Draw',{timeDeltaSecs=1.1}); emit('Logic'); assert(tasksWindow()==tw)
emit('Draw',{timeDeltaSecs=1.1}); emit('Logic'); local tall=tasksWindow()
assert(tall~=tw and tw.destroyed and tall.options.width==520 and #tall.children==5+20,#tall.children)
assert(values.tasksW==520 and values.tasksH==tasks.CHROME+20*tasks.ROW and tall.children[7].content=='Extra · Visit Nardah')
assert(tasks.rowsFor(0)==tasks.MIN_ROWS and tasks.rowsFor(5000)==tasks.MAX_ROWS)
tw=tall
-- A picker that pages: More past the rows held asks for them with ?from= at once.
local function paged(from,total)
  local rows={}
  for i=from+1,math.min(from+tasks.CHUNK,total) do rows[#rows+1]='{"id":"t'..i..'","label":"Task '..i..'","category":"Skills"}' end
  return {responseCode=200,data='{"v":1,"ready":true,"stale":false,"stateRevision":5,"chunkId":"13613","hereKnown":true,"here":[],"hereCount":0,'..
    '"all":['..table.concat(rows,',')..'],"allFrom":'..from..',"allCount":'..total..'}'}
end
-- Answers reports until the window asks for its list; returns that request and the seconds it took.
local function taskAsk()
  local seen=#requests
  for step=1,30 do
    emit('Draw',{timeDeltaSecs=1.1}); emit('ServerLogic')
    while seen<#requests do
      seen=seen+1; local r=requests[seen]
      if r.path:find('^/api/plugin/v1/tasks') then return r,step end
      r.callback({responseCode=200,data='{"state":"locked","chunkId":"13613"}'})
    end
  end
  error('the window never asked for its tasks')
end
-- With pages, the pager row sits under the view row: Prev and Next, then count, status, rows.
local function line(i) return tasksWindow().children[i].content end
local function press(n,label)
  for _=1,n do for _,c in ipairs(tasksWindow().children) do if c.content==label then c.action() end end end
  emit('Logic')
end
local ask,steps=taskAsk(); assert(ask.path=='/api/plugin/v1/tasks'); ask.callback(paged(0,124)); emit('Logic')
assert(line(4)=='Prev' and line(5)=='Next','the pager appears once there are pages')
assert(line(6)=='All active: 124 · 1 / 7' and line(8)=='Skills · Task 1',line(6))
press(4,'Next'); assert(line(6)=='All active: 124 · 5 / 7' and line(27)=='Skills · Task 100')
press(1,'Next'); assert(line(6)=='All active: 124 · 6 / 7' and line(7)=='loading…' and line(8)=='',line(6))
ask,steps=taskAsk(); assert(ask.path=='/api/plugin/v1/tasks?from=100' and steps<=2,ask.path..' '..steps)
ask.callback(paged(100,124)); emit('Logic')
assert(line(8)=='Skills · Task 101' and line(27)=='Skills · Task 120')
press(1,'Next'); assert(line(6)=='All active: 124 · 7 / 7' and line(11)=='Skills · Task 124' and line(12)=='')
press(1,'Next'); assert(line(6)=='All active: 124 · 7 / 7','Next stops at the last page')
-- Prev past the rows held asks for the rows ending at that page.
press(2,'Prev'); ask=taskAsk(); assert(ask.path=='/api/plugin/v1/tasks',ask.path); ask.callback(paged(0,124)); emit('Logic')
assert(line(6)=='All active: 124 · 5 / 7' and line(8)=='Skills · Task 81')
-- A refused ?from= (older picker, or a client that drops the query) falls back to the first 100.
press(1,'Next'); ask=taskAsk(); assert(ask.path=='/api/plugin/v1/tasks?from=100'); ask.callback({responseCode=400,data='{"message":"no"}'})
ask=taskAsk(); assert(ask.path=='/api/plugin/v1/tasks',ask.path); ask.callback(paged(0,124)); emit('Logic')
assert(line(6)=='All active: 124 · 5 / 5' and line(7)=='showing the first 100',line(6))
reports=#requests
-- No new request inside the refresh interval; a picker without the route never blocks reports.
emit('ServerLogic'); assert(#requests==reports)
emit('Draw',{timeDeltaSecs=16}); emit('ServerLogic')
if last().path=='/api/plugin/v1/report' then last().callback({responseCode=200,data='{"state":"locked","chunkId":"13613"}'}); emit('Draw',{timeDeltaSecs=1.1}); emit('ServerLogic') end
assert(last().path=='/api/plugin/v1/tasks'); last().callback({responseCode=401,data='{"message":"no"}'})
emit('Draw',{timeDeltaSecs=1.1}); emit('Logic')
assert(line(7):find('no in%-game task list'),line(7))
local count=#requests; emit('Draw',{timeDeltaSecs=20}); emit('ServerLogic')
assert(#requests==count or last().path=='/api/plugin/v1/report','a refused task list waits five minutes')
-- Another character on this PC: everything pauses until the key is moved on purpose.
-- Draw only counts deltas under 60 s, so time moves in 10 s steps.
-- Logic runs too, as in the client: it is where a request that never answers times out.
local function advance(seconds) for _=1,math.ceil(seconds/10) do emit('Draw',{timeDeltaSecs=10}); emit('ServerLogic'); emit('Logic') end end
local function quiet(seconds,why) local n=#requests; advance(seconds); assert(#requests==n,why) end
local function sends(why) local n=#requests; advance(70)
  for _=1,3 do local r=last(); r.callback({responseCode=200,data='{"state":"locked","chunkId":"13613"}'}); advance(10) end
  assert(#requests>n,why)
end
local function settingsLine(text) for _,c in ipairs(settings.children) do if (c.content or ''):find(text) then return true end end end
advance(70); local inflight=last()
who='Bravo'
-- The reply to a request sent before the switch still lands, and nothing follows it. Its
-- status belongs to the old character: no name from it, and no roll toast.
local rollsBefore=0; for _,b in ipairs(windows) do if b.title=='Roll waiting' then rollsBefore=rollsBefore+1 end end
inflight.callback({responseCode=200,data='{"state":"locked","chunkId":"13613","chunkName":"Stale name",'..
  '"pendingRoll":[{"chunkId":"99","chunkName":"Elsewhere"}]}'})
quiet(400,'no report or task fetch for another character')
emit('Logic'); assert(panelWindow().children[3].content:find('another character'),panelWindow().children[3].content)
for _,b in ipairs(windows) do if b.title=='Roll waiting' then rollsBefore=rollsBefore-1 end end
assert(rollsBefore==0,"a paused character's stale status toasts nothing")
-- Another character forgets the last one's chunk names.
assert(panelWindow().children[1].content=='Chunk 13613',panelWindow().children[1].content)
local before=#requests; test.action(); assert(#requests==before)
who=''; quiet(70,'an empty name waits'); emit('Logic'); assert(panelWindow().children[3].content:find('Waiting for your character'))
who,valid='Alpha',false; quiet(70,'an invalid entity waits'); valid=true
-- Another character's key is never moved over: Settings offers no rebind for a bound key, and
-- Bravo gets going by saving a key of its own.
local function hasButton(label) for _,c in ipairs(settings.children) do if c.content==label and c.action then return true end end end
assert(not hasButton('Use key on this character'),'a bound key has no rebind button')
who='Bravo'; emit('ServerLogic'); emit('Draw',{timeDeltaSecs=1.1}); emit('Logic')
assert(panelWindow().children[3].content:find("own key"),panelWindow().children[3].content)
who=nil; key.content='synthetic'; save.action(); assert(savedOwner()=='Alpha') -- no name yet: unchanged
quiet(70,'still paused')
-- Pasting Alpha's key on Bravo is refused: Save never rebinds a key saved for another character.
who='Bravo'; key.content='synthetic'; save.action()
assert(savedKey()=='synthetic' and savedOwner()=='Alpha' and settingsLine("another character's"),'pasted key refused')
quiet(70,"Alpha's key never goes out as Bravo")
key.content='synthetic-bravo'; save.action(); assert(savedKey()=='synthetic-bravo' and savedOwner()=='Bravo')
sends("reports resume with Bravo's own key")
-- Storage that can't be read or written never lets another character through.
broken['get:personalKey']=true; who='Charlie'; quiet(70,'unreadable key record pauses')
broken['get:personalKey']=nil; assert(savedOwner()=='Bravo'); quiet(70,"still Bravo's key")
-- An unbound legacy key never auto-binds; it stays paused until explicitly bound in Settings.
values.personalKey='synthetic-bravo'; values.keyOwner=nil; quiet(70,'an unbound key stays paused without auto-binding')
assert(savedOwner()==nil)
emit('Logic'); assert(hasButton('Use key on this character'),'an unbound key offers the bind button')
click('Use key on this character'); assert(savedOwner()=='Charlie' and settingsLine('Key now used on Charlie'))
sends('reports resume after explicit bind')
emit('Logic'); assert(not hasButton('Use key on this character'),'the button goes once the key is bound')
-- A beta setting that can't be read pauses reports instead of sending them as live.
broken['get:beta']=true; quiet(70,'an unreadable beta setting pauses reports')
broken['get:beta']=nil; sends('reports resume once the beta setting reads')
local function lastWorld() for i=#requests,1,-1 do if requests[i].path=='/api/plugin/v1/report' then return require('json').decode(requests[i].body).world end end end
assert(lastWorld().beta==false,'an absent beta setting still reports live')
values.beta=true; sends('a ticked beta setting reports'); assert(lastWorld().beta==true,'a ticked beta setting reports beta')
values.beta=false; sends('an unticked beta setting reports'); assert(lastWorld().beta==false,'an unticked beta setting reports live')
values.beta=nil
-- A Forget that can't delete the key keeps its owner, says so, and the key stays bound.
broken['delete:personalKey']=true; forget.action()
assert(savedKey()=='synthetic-bravo' and savedOwner()=='Charlie' and settingsLine("Couldn't remove the key"))
broken['delete:personalKey']=nil; who='Delta'; quiet(70,'a key that survived Forget stays with its owner')
-- A key read that works once and then fails can't skip the owner check.
for _=1,4 do broken['get:personalKey']=nth(3,4); local n=#requests; test.action(); assert(#requests==n,"flaky key read sent Charlie's key as Delta") end
broken['get:personalKey']=nil
-- A Save that fails never leaves a key with the wrong character: key and owner are written
-- atomically in personalKey, so a failed or lost write keeps the previous pair intact.
broken['set:personalKey']=true; key.content='second'; save.action(); broken['set:personalKey']=nil
assert(savedKey()=='synthetic-bravo' and savedOwner()=='Charlie' and settingsLine("Couldn't save the key"))
quiet(70,'Delta never gets the old key')
who='Delta'; key.content='second'; save.action(); assert(savedKey()=='second' and savedOwner()=='Delta')
sends('a repeated Save works')
-- A legacy unfinished PENDING pair cannot be bound via "Use key on this character"; only Save finishes it.
values.personalKey='third'; values.keyOwner=idMod.PENDING
who='Charlie'; quiet(70,'the unfinished key waits'); who='Delta'; quiet(70,'and the old owner never sends it')
emit('Logic'); assert(not hasButton('Use key on this character'),'an unfinished Save offers no bind; only Save finishes it')
-- Nor when the owner can't be read at that moment: it may be an unfinished Save.
broken['get:keyOwner']=true; emit('Draw',{timeDeltaSecs=1.1}); emit('Logic'); broken['get:keyOwner']=nil
assert(not hasButton('Use key on this character'))
assert(savedOwner()==idMod.PENDING,'no rebind over an unreadable owner'); quiet(70,'and nothing is sent once reads recover')
local before=#requests; test.action(); assert(#requests==before)
values.keySaving=require('sha256').hex('third')..' Charlie'
who='Charlie'; key.content='third'; save.action(); assert(savedKey()=='third' and savedOwner()=='Charlie')
sends('the key works once Save finishes')
-- Writes that claim success but don't stick, and read-backs that fail, are caught too.
lost.personalKey=true; key.content='fourth'; save.action(); lost.personalKey=nil
assert(savedKey()=='third' and savedOwner()=='Charlie' and settingsLine("Couldn't save the key"))
key.content='fourth'; save.action(); assert(savedKey()=='fourth' and savedOwner()=='Charlie'); sends('recovered')
-- The key's read-back fails after Save's claimed() read: reports Couldn't save the key, and
-- the atomic record is only ever (fifth, Delta) or (fourth, Charlie), never mixed.
who='Delta'; broken['get:personalKey']=nth(3,4); key.content='fifth'; save.action(); broken['get:personalKey']=nil
assert(settingsLine("Couldn't save the key"))
assert((savedKey()=='fifth' and savedOwner()=='Delta') or (savedKey()=='fourth' and savedOwner()=='Charlie'))
key.content='fifth'; save.action(); assert(savedKey()=='fifth' and savedOwner()=='Delta'); sends('and Save recovers')
-- Achievements go only to a picker that lists them in `accepts`, each part in its own report.
local json=require('json')
local function bodies(from) local out={}
  for i=from,#requests do local b=requests[i].body; if b then out[#out+1]=json.decode(b) end end
  return out
end
for _,b in ipairs(bodies(1)) do assert(b.achievements==nil,'a picker that never listed achievements got them') end
-- Advance in 10 s steps, answering each new request with reply(body).
local function pump(seconds,reply) local from=#requests+1
  for _=1,math.ceil(seconds/10) do
    advance(10)
    for i=from,#requests do local r=requests[i]
      if r.callback and not r.answered then r.answered=true; r.callback(reply(r.body and json.decode(r.body))) end
    end
  end
  return bodies(from)
end
-- A fake picker that assembles parts like the real one and reports how far it got.
-- A set it already finished is acknowledged as complete, not assembled again.
local held,done=nil,{}
local function picker(b)
  local a=b and b.achievements
  if a and done[a.snapshot] then held={snapshot=a.snapshot,received=a.parts,parts=a.parts}
  elseif a and a.part==1 then held={snapshot=a.snapshot,received=1,parts=a.parts}
  elseif a and held and held.snapshot==a.snapshot and held.parts==a.parts and a.part==held.received+1 then held.received=a.part end
  if held and held.received==held.parts then done[held.snapshot]=true end
  return {responseCode=200,data=json.encode({state='locked',chunkId='13613',accepts=json.array({'achievements'}),achievements=held})}
end
local function withAchievements(list) local out={} for _,b in ipairs(list) do if b.achievements then out[#out+1]=b end end return out end
local got=withAchievements(pump(120,picker))
assert(#got==1,'one part for a small set: '..#got)
local a=got[1].achievements
assert(a.part==1 and a.parts==1 and #a.complete==1 and a.complete[1][1]==11 and a.complete[1][2]=='Mock achievement')
assert(got[1].diagnostics==nil and got[1].skills==nil and got[1].quests==nil,'a part travels alone')
assert(#withAchievements(pump(700,picker))==0,'an unchanged set is not sent again')
-- A picker restart forgets the set; the plugin notices from status and sends it once more.
held,done=nil,{}; assert(#withAchievements(pump(120,picker))==1,'resent after a picker restart')
-- A refusal backs off; a new completion waits out the back-off.
config.Achievement.B.progress=-2
local refuse=function(b) return b and b.achievements and {responseCode=400,data='{"message":"bad field"}'} or picker(b) end
got={}; for _=1,70 do got=withAchievements(pump(10,refuse)); if #got>0 then break end end
assert(#got>=1 and got[1].achievements.complete[2][1]==12,'the new completion is offered')
assert(#withAchievements(pump(1500,picker))==0,'a refused set waits half an hour')
assert(#withAchievements(pump(400,picker))>=1,'then tries again')
-- Turning the setting off stops them, even for a new set.
values.sendAchievements=false; config.Achievement.C={id=13,name='Third',category=3,subCategory=-1,progress=-2}
assert(#withAchievements(pump(700,picker))==0,'the setting turns them off')
-- A saved opt-out that can't be read stays an opt-out.
broken['get:sendAchievements']=true; config.Achievement.C.name='Third, renamed'
assert(#withAchievements(pump(700,picker))==0,'an unreadable opt-out still holds')
broken['get:sendAchievements']=nil; config.Achievement.C.name='Third'
values.sendAchievements=true
assert(#withAchievements(pump(120,picker))==1,'and back on')
-- Going back to a set the picker already finished (A, B, then A again) is one part, then quiet.
config.Achievement.C.progress=1
assert(#withAchievements(pump(700,picker))==1,'the earlier set is offered once')
assert(#withAchievements(pump(700,picker))==0,'and acknowledged, not resent')
-- Multi-part sets: parts go in order until the picker holds them all, through a 429,
-- a picker restart mid-set and a 400 on an ordinary report.
for i=1,700 do config.Achievement['M'..i]={id=1000+i,name='Multi part achievement number '..i,category=3,subCategory=-1,progress=-2} end
local function parts(list) local out={} for _,b in ipairs(list) do if b.achievements then out[#out+1]=b.achievements.part end end return out end
local busy=0
-- The 429 has no Retry-After header, which once threw inside the reply handler.
local slow=function(b) if b and b.achievements and busy<1 then busy=busy+1; return {responseCode=429,data='{}'} end return picker(b) end
local sent=parts(pump(700,slow)); assert(busy==1,'one 429')
assert(#sent>=3 and held.parts==sent[#sent] and held.received==held.parts,'every part arrives: '..table.concat(sent,','))
for i=2,#sent do assert(sent[i]==sent[i-1] or sent[i]==sent[i-1]+1,'parts in order: '..table.concat(sent,',')) end
local total=held.parts
-- A new completion mid-set, then the picker restarts after part 2: the plugin starts the new set over.
config.Achievement.M701={id=1701,name='One more',category=3,subCategory=-1,progress=-2}
local restarted=false
local forgetful=function(b) local r=picker(b); if not restarted and held and held.received==2 then restarted=true; held,done=nil,{} end; return r end
sent=parts(pump(900,forgetful)); assert(restarted,'the restart happened')
assert(held.received==held.parts and held.parts==total,'the set completes after a restart: '..table.concat(sent,','))
-- A 400 on an ordinary report (no achievements in it) doesn't stop parts.
config.Achievement.M702={id=1702,name='And one more',category=3,subCategory=-1,progress=-2}
local picky=function(b) if b and not b.achievements then return {responseCode=400,data='{"message":"bad position"}'} end return picker(b) end
pump(900,picky); assert(held.received==held.parts,'parts complete despite ordinary 400s')
for i=1,702 do config.Achievement['M'..i]=nil end
-- Worn and backpack items go only to a picker that lists `items`, alone, and stop once acknowledged.
local function container(id,name) return {slotCount=1,isValid=true,GetSlot=function() return {obj={id=id,name=name},count=1} end} end
local invs={[93]=container(857,'Yew shortbow'),[94]=container(34830,'Gud raider chainbody')}
config.Inv={}; Inventory={Find=function(which) return invs[which] end}
emit('InventoryUpdated',{})
local function withItems(list) local out={} for _,b in ipairs(list) do if b.items then out[#out+1]=b end end return out end
-- Long enough to clear the back-off the ordinary 400s above left behind.
local plain=pump(600,picker)
assert(#plain>0 and #withItems(plain)==0,'a picker that never listed items gets none')
local ack
local function itemPicker(b)
  if b and b.items then
    local events=b.items.journal.events
    ack={snapshot=b.items.snapshot,journal={id=b.items.journal.id,event=events[#events] and events[#events][1] or (ack and ack.journal.event) or 0}}
  end
  return {responseCode=200,data=json.encode({state='locked',chunkId='13613',accepts=json.array({'achievements','items'}),achievements=held,items=ack})}
end
got=withItems(pump(120,itemPicker)); assert(#got==1,'one items report: '..#got)
local b=got[1]
assert(b.skills==nil and b.quests==nil and b.diagnostics==nil and b.achievements==nil,'items travel alone')
assert(b.items.worn[1][2]==34830 and b.items.backpack[1][2]==857 and #b.items.journal.events==1)
assert(#withItems(pump(700,itemPicker))==0,'an acknowledged reading is not sent again')
local deliveredJournal
-- Each character and destination keeps its own journal key (itemJournal.<hash>).
assert(values.itemJournal==nil,'nothing in the old single-key catalog')
for k,v in pairs(values) do
  if k:find('^itemJournal%.%x+$') then local slot=json.decode(v); if slot.id==b.items.journal.id then deliveredJournal=slot end end
end
assert(deliveredJournal and #deliveredJournal.events==0,'acknowledged events leave the destination journal')
invs[94]=container(34828,'Gud raider shield'); emit('InventoryUpdated',{})
got=withItems(pump(30,itemPicker)); assert(#got==1 and got[1].items.journal.events[1][2]==34828,'a change goes soon')
invs[94]=container(34832,'Gud raider axe'); emit('InventoryUpdated',{})
local refuse=function(b) return b and b.items and {responseCode=400,data='{"message":"bad field"}'} or itemPicker(b) end
got={}; for _=1,10 do got=withItems(pump(10,refuse)); if #got>0 then break end end
assert(#got==1,'the refused reading was offered')
assert(#withItems(pump(1500,itemPicker))==0,'a refused reading waits half an hour')
assert(#withItems(pump(400,itemPicker))>=1,'then tries again')
-- HTTP 413 also backs off items for half an hour.
invs[94]=container(34834,'Gud raider helm'); emit('InventoryUpdated',{})
local tooLarge=function(b) return b and b.items and {responseCode=413,data='{"message":"too large"}'} or itemPicker(b) end
got={}; for _=1,10 do got=withItems(pump(10,tooLarge)); if #got>0 then break end end
assert(#got==1,'the 413 reading was offered')
assert(#withItems(pump(1500,itemPicker))==0,'a 413 reading waits half an hour')
assert(#withItems(pump(400,itemPicker))>=1,'then tries again')
values.sendItems=false; invs[93]=container(1205,'Adamant dagger'); emit('InventoryUpdated',{})
assert(#withItems(pump(120,itemPicker))==0,'the setting turns items off')
values.sendItems=true; assert(#withItems(pump(120,itemPicker))==1,'and back on')
-- Sync now reads at once and reports from the next tick: here a backpack change the client sent no
-- event for, then progress with diagnostics. A reading the picker holds isn't sent twice.
assert(#withItems(pump(30,itemPicker))==0,'no items before the press')
-- Sync now lives on the Home page (and in Settings), no longer on the panel.
local function homeButton(label)
  local function find() for _,c in ipairs(views[#views].children) do if c.content==label then return c end end end
  if not find() then
    for _,c in ipairs(views[#views].children) do if c.content=='Back' then c.action() end end
    emit('Logic')
  end
  return find()
end
for _,c in ipairs(panelWindow().children) do assert(c.content~='Sync now','Sync now left the panel') end
invs[93]=container(1215,'Dragon dagger')
homeButton('Sync now').action(); emit('Draw',{timeDeltaSecs=1.1}); emit('Logic')
assert(panelWindow().children[3].content=='Syncing…',panelWindow().children[3].content)
local before=#requests; pump(20,itemPicker); got=bodies(before+1)
assert(got[1].items and got[1].items.backpack[1][2]==1215 and #withItems(got)==1,'the new reading goes first')
local plainAfter; for i=before+1,#requests do local b=requests[i].body and json.decode(requests[i].body); if b and not b.items and not b.achievements then plainAfter=b end end
assert(plainAfter and plainAfter.diagnostics and plainAfter.skills,'then progress and diagnostics')
-- Healthy again: the panel says nothing about the connection (no ticking "Synced" counter).
emit('Draw',{timeDeltaSecs=1.1}); emit('Logic'); assert(panelWindow().children[3].content=='',panelWindow().children[3].content)
click('Sync now'); assert(settingsLine('Syncing now'),'Settings has Sync now too')
assert(#withItems(pump(30,itemPicker))==0,'a held reading is not sent twice')
-- A picker that accepts the pouch, belt and bank: they ride in items, and bank parts follow, each alone.
invs[623]=container(995,'Coins')
var={VarPlayer={{configName='TOOLBELT_NOOSE_WAND',id=-3008,value=1,isVarBit=true},{configName='TOOLBELT_RAND_KNIFE',id=-3014,value=1,isVarBit=true}}}
local bankHeld
local function fullPicker(b)
  if b and b.bank and b.bank.part==b.bank.parts then bankHeld={snapshot=b.bank.snapshot} end
  local r=json.decode(itemPicker(b).data); r.accepts=json.array({'achievements','items','pouch','toolbelt','bank'}); r.bank=bankHeld
  return {responseCode=200,data=json.encode(r)}
end
local function withBank(list) local out={} for _,b in ipairs(list) do if b.bank then out[#out+1]=b end end return out end
-- An older picker that lists only items: items still go, without the new fields, and no bank.
invs[95]=container(1359,'Rune hatchet')
emit('GameStateChanged',{newState=10}); emit('GameStateChanged',{newState=30})
got=pump(120,itemPicker)
local older=withItems(got)
assert(#older>=1,'items still go to an older picker')
for _,b in ipairs(older) do assert(b.items.pouch==nil and b.items.toolbelt==nil,'no new fields for an older picker') end
for _,b in ipairs(got) do assert(b.bank==nil,'no bank for an older picker') end
invs[95]=nil
-- Login reads the belt varbits once; log in again so this run finds them.
emit('GameStateChanged',{newState=10}); emit('GameStateChanged',{newState=30})
got=pump(120,fullPicker)
local withExtras=withItems(got)
assert(#withExtras>=1,'items go again for the new fields')
local last=withExtras[#withExtras].items
assert(last.pouch[1][2]==995 and #last.toolbelt==1 and last.toolbelt[1][1]=='NOOSE_WAND','pouch and belt ride along')
assert(#withBank(got)==0,'no bank before it is opened')
invs[95]=container(995,'Coins'); emit('InventoryUpdated',{inv={id=95}})
got=pump(30,fullPicker); local banks=withBank(got)
assert(#banks==1 and banks[1].bank.rows[1][1]==995 and banks[1].bank.parts==1,'the bank goes once opened')
local bb=banks[1]
assert(bb.items==nil and bb.skills==nil and bb.diagnostics==nil and bb.achievements==nil,'a bank part travels alone')
assert(#withBank(pump(700,fullPicker))==0,'an acknowledged bank is not sent again')
-- A picker that forgets the bank (a restart) gets it again; Sync now sends at once.
bankHeld=nil; local fresh=function(b) local r=fullPicker(b); if not (b and b.bank) then local d=json.decode(r.data); d.bank=nil; r.data=json.encode(d) end; return r end
homeButton('Sync now').action(); assert(#withBank(pump(30,fresh))==1,'the forgotten bank goes again')
var=nil; invs[95],invs[623]=nil,nil
config.Inv,Inventory=nil,nil
-- A refused key ends Sync now at once: its problem shows instead of "Syncing…", and another
-- press says what is wrong rather than starting again.
-- A picker that can't be reached during a Sync now says so, rather than "Syncing…".
homeButton('Sync now').action(); emit('Draw',{timeDeltaSecs=1.1}); emit('Logic')
assert(panelWindow().children[3].content=='Syncing…',panelWindow().children[3].content)
pump(10,function() return {responseCode=503,data='{}'} end)
emit('Draw',{timeDeltaSecs=1.1}); emit('Logic')
assert(panelWindow().children[3].content=="Can't reach the picker; retrying",panelWindow().children[3].content)
homeButton('Sync now').action(); emit('Draw',{timeDeltaSecs=1.1}); emit('Logic')
pump(20,function() return {responseCode=401,data='{"message":"no"}'} end)
emit('Draw',{timeDeltaSecs=1.1}); emit('Logic')
assert(panelWindow().children[3].content=='Key not accepted; paste a new key in Settings',panelWindow().children[3].content)
click('Sync now'); assert(settingsLine('Key not accepted'),'Sync now names the refused key')
emit('Draw',{timeDeltaSecs=1.1}); emit('Logic')
assert(panelWindow().children[3].content=='Key not accepted; paste a new key in Settings','still no Syncing…')
-- A key that needs the player (here: no permission) also comes before Syncing…
allowed=false; click('Sync now'); assert(settingsLine('Allow web access'),'Sync now names the missing permission')
allowed=true
-- A Settings-initiated Sync now updates Settings when a 401 arrives instead of sticking on "Syncing now…".
emit('GameStateChanged',{newState=10}); emit('GameStateChanged',{newState=30}); emit('Draw',{timeDeltaSecs=1.1}); emit('Logic')
pump(20,function() return {responseCode=200,data='{"state":"locked","chunkId":"13613"}'} end)
click('Sync now'); assert(settingsLine('Syncing now'),'Settings shows Syncing now')
pump(20,function() return {responseCode=401,data='{"message":"no"}'} end)
emit('Draw',{timeDeltaSecs=1.1}); emit('Logic')
assert(settingsLine('Key not accepted'),'Settings updates to key rejection on 401')
-- A Sync now when location is missing shows the blocking reason instead of "Syncing…".
emit('GameStateChanged',{newState=10}); emit('GameStateChanged',{newState=30}); emit('Draw',{timeDeltaSecs=1.1}); emit('Logic')
pump(20,function() return {responseCode=200,data='{"state":"locked","chunkId":"13613"}'} end)
World.IsRegion=function() return true end; World.GetRegionSourceForCoordGrid=function() return nil end
emit('Draw',{timeDeltaSecs=1.1}); emit('ServerLogic')
click('Sync now'); assert(settingsLine('Instance %(location hidden%)'),'Sync now names hidden instance')
World.IsRegion=function() return false end
-- A missing Date header (unavailable picker clock) surfaces ahead of Syncing….
local savedOS=os; os=nil
emit('GameStateChanged',{newState=10}); emit('GameStateChanged',{newState=30}); emit('Draw',{timeDeltaSecs=1.1}); emit('Logic')
pump(20,function() return {responseCode=200,data='{"state":"locked","chunkId":"13613"}',header={}} end)
homeButton('Sync now').action(); emit('Draw',{timeDeltaSecs=1.1}); emit('Logic')
assert(panelWindow().children[3].content=='Picker reply incomplete; retrying',panelWindow().children[3].content)
os=savedOS
emit('GameStateChanged',{newState=10}); emit('GameStateChanged',{newState=30}); emit('Draw',{timeDeltaSecs=1.1}); emit('Logic')
-- Closing stays closed; logging out and back in keeps it closed.
tw=tasksWindow(); tw.options.onClose(); emit('Draw',{timeDeltaSecs=1.1}); emit('Logic'); assert(tw.destroyed and values.tasksWindow==false)
do
  -- Sync and safety: hops, Test connection, beta read-back, Sync now, the Logic clock and the
  -- two settings views.
  local function latest() return requests[#requests] end
  local function okReply() return {responseCode=200,data='{"state":"locked","chunkId":"13613","player":{"id":"p1","name":"Delta"}}'} end
  local function answer(r, reply) r.answered=true; r.callback(reply or okReply()) end
  local function body(r) return r.body and json.decode(r.body) end
  local function panelLine() return panelWindow().children[3].content end
  who='Delta'; pump(30,okReply); emit('Draw',{timeDeltaSecs=1.1}); emit('Logic')
  -- Test connection names the character the picker knows the key by, from a check made now.
  local n=#requests; test.action(); assert(#requests==n+1 and latest().path=='/api/plugin/v1/status','a fresh check')
  assert(settingsLine('Checking the connection')); answer(latest())
  assert(settingsLine('Connected as Delta'),'Test connection names the character')
  emit('Draw',{timeDeltaSecs=1.1}); emit('Logic')
  -- A press while a report is under way waits for that report's reply, which is fresh.
  sq.z=47; emit('Draw',{timeDeltaSecs=1.1}); emit('ServerLogic'); emit('Draw',{timeDeltaSecs=1.1}); emit('ServerLogic')
  local busyReq=latest(); assert(busyReq.path=='/api/plugin/v1/report' and not busyReq.answered)
  n=#requests; test.action(); assert(#requests==n,'no second request while one is under way')
  assert(settingsLine('Checking the connection') and not settingsLine('Connected as Delta'),'a cached status never answers')
  answer(busyReq); emit('Draw',{timeDeltaSecs=1.1}); emit('Logic')
  assert(settingsLine('Connected as Delta'),'the report reply answers the waiting press')
  -- A reply that landed in the same clock second, just before the press, never answers it.
  sq.z=48; emit('Draw',{timeDeltaSecs=1.1}); emit('ServerLogic'); emit('Draw',{timeDeltaSecs=1.1}); emit('ServerLogic')
  local sameReq=latest(); assert(sameReq.path=='/api/plugin/v1/report' and not sameReq.answered)
  answer(sameReq); test.action(); emit('ServerLogic')
  assert(settingsLine('Checking the connection') and not settingsLine('Connected as Delta'),'an earlier reply never answers')
  pump(10,okReply); emit('Draw',{timeDeltaSecs=1.1}); emit('Logic')
  assert(settingsLine('Connected as Delta'),'the next reply does')
  sq.z=46
  assert(settingsLine('chunkpicker%.ca > More > Game plugin'),'the key hint says where keys come from')
  -- A world hop drops the request under way and reports nothing until the game is back; the
  -- game then carries on without starting over.
  sq.z=46; emit('Draw',{timeDeltaSecs=1.1}); emit('ServerLogic'); emit('Draw',{timeDeltaSecs=1.1}); emit('ServerLogic')
  local hopReq=latest(); assert(hopReq.path=='/api/plugin/v1/report' and not hopReq.answered and body(hopReq).position.z==46)
  local hopPanel=panelWindow()
  emit('GameStateChanged',{newState=37}); assert(hopReq.cancelled,'a hop drops the request under way')
  n=#requests; for _=1,10 do emit('Draw',{timeDeltaSecs=1}); emit('ServerLogic'); emit('Logic') end
  assert(#requests==n,'nothing goes out during the hop'); assert(shows(hopPanel,'Reconnecting…'))
  emit('GameStateChanged',{newState=30}); emit('Draw',{timeDeltaSecs=1.1}); emit('ServerLogic')
  assert(#requests==n+1 and latest().path=='/api/plugin/v1/report','reports resume without a fresh status request')
  assert(panelWindow()==hopPanel and not hopPanel.destroyed); answer(latest())
  -- A loading screen whose GAME event never comes is lifted by ServerLogic once it has lasted.
  emit('GameStateChanged',{newState=40}); n=#requests
  for _=1,10 do emit('Draw',{timeDeltaSecs=1}); emit('ServerLogic'); emit('Logic') end
  assert(#requests==n and shows(hopPanel,'Loading…'),'a loading screen waits')
  for _=1,10 do emit('Draw',{timeDeltaSecs=1}); emit('ServerLogic'); emit('Logic') end
  assert(not shows(panelWindow(),'Loading…'),'a missed GAME event lifts the pause in time')
  -- Another character after a hop starts everything afresh.
  emit('GameStateChanged',{newState=37}); who='Echo'; emit('GameStateChanged',{newState=30})
  emit('Draw',{timeDeltaSecs=1.1}); emit('ServerLogic'); emit('Logic')
  assert(hopPanel.destroyed and panelWindow()~=hopPanel,'another character starts afresh')
  assert(panelLine():find('another character'),panelLine())
  who='Delta'; emit('Draw',{timeDeltaSecs=1.1}); emit('ServerLogic'); pump(30,okReply)
  -- A beta tick that doesn't read back pauses reports, says so, and is written again each second.
  lost.beta=true; checkbox('beta').options.onChange(nil,nil,'beta',true)
  assert(settingsLine("Couldn't save that setting"),'a write that did not stick says so')
  emit('Draw',{timeDeltaSecs=1.1}); emit('Logic'); assert(panelLine():find("Couldn't save a setting"),panelLine())
  quiet(30,'reports pause until the beta setting saves')
  lost.beta=nil; emit('Draw',{timeDeltaSecs=1.1}); emit('Logic'); assert(values.beta==true,'Logic writes it again')
  sends('reports resume once it saves'); assert(lastWorld().beta==true)
  -- A beta change drops what was read on the other world: items go again, tagged with it.
  config.Inv={}; Inventory={Find=function(which) return invs[which] end}; invs[93]=container(857,'Yew shortbow'); invs[94]=nil
  emit('InventoryUpdated',{}); pump(120,itemPicker)
  assert(#withItems(pump(120,itemPicker))==0,'held items are not sent again')
  checkbox('beta').options.onChange(nil,nil,'beta',false); assert(values.beta==false)
  local again=withItems(pump(60,itemPicker))
  assert(#again>=1 and again[1].world.beta==false,'a beta change sends items again for the new world')
  config.Inv,Inventory=nil,nil; invs[93]=nil
  pump(30,okReply)
  -- Sync now doesn't wait out the one-second settle after a move.
  emit('Draw',{timeDeltaSecs=11}); sq.z=45; emit('ServerLogic'); n=#requests
  homeButton('Sync now').action(); emit('ServerLogic')
  assert(#requests==n+1 and body(latest()).position.z==45,'Sync now reports the new square at once')
  -- A reply to a report that left before the press leaves "Syncing…" up; the next one ends it.
  local early=latest(); assert(not early.answered)
  emit('Draw',{timeDeltaSecs=11}); homeButton('Sync now').action(); answer(early)
  emit('Draw',{timeDeltaSecs=1.1}); emit('Logic'); assert(panelLine()=='Syncing…',panelLine())
  pump(30,okReply); emit('Draw',{timeDeltaSecs=1.1}); emit('Logic'); assert(panelLine()=='',panelLine())
  -- A client that stops drawing (minimised) keeps time through Logic: a move still reports.
  sq.z=46; emit('ServerLogic'); n=#requests
  for _=1,25+60 do emit('Logic') end
  emit('ServerLogic'); assert(#requests==n+1 and body(latest()).position.z==46,'the Logic clock lets a move settle')
  answer(latest())
  -- The shading style is read once and kept until a shade setting changes in Settings.
  local shade=shapes['chunk-picker-shading-1']; assert(shade and shade.visible)
  click('Normal'); assert(shade.lineWidth==3)
  values.shadeWidth='thick'; emit('Draw',{timeDeltaSecs=1.1}); emit('ServerLogic'); assert(shade.lineWidth==3,'a cached style')
  click('Thick'); assert(shade.lineWidth==6,'a Settings change reads it again')
  -- The hub page and the window show the same choices, the active one marked.
  click('Open in a bigger window'); local sw2=settingsWindow()
  local function lineIn(view,prefix) for _,c in ipairs(view.children) do if (c.content or ''):find(prefix,1,true)==1 then return c.content end end end
  assert(lineIn(sw2,'Line width:'):find('• Thick',1,true),lineIn(sw2,'Line width:'))
  click('Thin'); assert(lineIn(sw2,'Line width:'):find('• Thin',1,true) and lineIn(settings,'Line width:'):find('• Thin',1,true))
  assert(not lineIn(sw2,'Line width:'):find('• Thick',1,true))
  -- A checkbox changed in the window rebuilds the hub page on the next tick to match.
  local function box(view,name) for _,g in ipairs(view.groups) do for _,c in ipairs(g.choices) do if c.value==name then return g,c end end end end
  local oldHub=hubView(); box(sw2,'warnRoll').options.onChange(nil,nil,'warnRoll',false)
  emit('Draw',{timeDeltaSecs=1.1}); emit('Logic')
  local _,roll=box(hubView(),'warnRoll'); assert(hubView()~=oldHub and roll.selected==false,'the hub follows the window')
  -- And one changed on the hub page rebuilds the window the same way.
  box(hubView(),'warnRoll').options.onChange(nil,nil,'warnRoll',true)
  emit('Draw',{timeDeltaSecs=1.1}); emit('Logic')
  local _,back=box(settingsWindow(),'warnRoll'); assert(settingsWindow()~=sw2 and sw2.destroyed and back.selected==true)
  -- Reset look puts every look setting back and both views show it.
  click('Reset look'); assert((values.shadeWidth or 'normal')=='normal' and settingsLine('Look reset to the defaults'))
  assert(lineIn(settingsWindow(),'Line width:'):find('• Normal',1,true)); assert(shade.lineWidth==3)
  -- A smaller client window moves the settings window back on screen in place.
  sw2=settingsWindow(); sw2.root:SetPos(700,500); root=component(nil,{width=sw2.root.width+200,height=sw2.root.height+200})
  emit('WindowSizeChanged'); assert(settingsWindow()==sw2 and not sw2.destroyed and sw2.root.x==200 and sw2.root.y==200)
  assert(values.settingsX==200 and values.settingsY==200)
  emit('Draw',{timeDeltaSecs=1.1}); emit('Logic'); assert(settingsWindow()==sw2,'and it is not rebuilt afterwards')
  sw2.options.onClose(); emit('Draw',{timeDeltaSecs=1.1}); emit('Logic')
  -- A server setting that can't be read pauses with a reason, never falling back to the default.
  pump(30,okReply); broken['get:server']=true; quiet(30,'an unreadable server setting pauses')
  emit('Draw',{timeDeltaSecs=1.1}); emit('Logic')
  assert(panelLine():find("Couldn't read the server setting",1,true),panelLine())
  broken['get:server']=nil; sends('reports resume once the server setting reads')
  -- A Sync now cut short by a reconnect says so instead of leaving "Syncing now…" up.
  pump(30,okReply); emit('Draw',{timeDeltaSecs=11})
  click('Sync now'); assert(settingsLine('Syncing now'))
  checkbox('sendSkills').options.onChange(nil,nil,'sendSkills',true)
  assert(settingsLine('Sync interrupted; reconnecting'),'an interrupted Sync now says so')
  pump(30,okReply)
  -- With items off, the diagnostics sent to the picker carry no item, pouch, belt or bank
  -- details; the Diagnostics view still shows them.
  values.sendItems=false; emit('Draw',{timeDeltaSecs=11}); n=#requests
  homeButton('Sync now').action(); pump(30,okReply)
  local sentLines; for i=n+1,#requests do local b=body(requests[i]); if b and b.diagnostics then sentLines=b.diagnostics end end
  assert(sentLines,'diagnostics went out')
  local itemsLine,bankLine
  for _,l in ipairs(sentLines) do
    if l:find('^Items:') then itemsLine=l end; if l:find('^Bank:') then bankLine=l end
    assert(not l:find('pouch=',1,true) and not l:find('belt=',1,true),'item details with items off: '..l)
  end
  assert(itemsLine=='Items: off' and bankLine=='Bank: off',tostring(itemsLine)..' | '..tostring(bankLine))
  values.sendItems=true
  -- A beta tick made during a world hop waits for the game: on the first tick back every reading
  -- is taken again for beta, before anything is sent.
  config.Inv={}; Inventory={Find=function(which) return invs[which] end}; invs[93]=container(857,'Yew shortbow'); invs[94]=nil
  local function both(b) picker(b); return itemPicker(b) end
  emit('InventoryUpdated',{}); pump(120,both)
  assert(#withItems(pump(120,both))==0 and #withAchievements(pump(120,both))==0,'everything held on live')
  emit('GameStateChanged',{newState=37}); checkbox('beta').options.onChange(nil,nil,'beta',true); assert(values.beta==true)
  n=#requests; for _=1,5 do emit('Draw',{timeDeltaSecs=1}); emit('ServerLogic'); emit('Logic') end
  assert(#requests==n,'nothing goes out during the hop')
  emit('GameStateChanged',{newState=30})
  local back=pump(120,both)
  local backItems,backAchievements=withItems(back),withAchievements(back)
  assert(#backItems>=1 and backItems[1].world.beta==true,'items go again, for beta')
  assert(#backAchievements>=1 and backAchievements[1].world.beta==true,'achievements go again, for beta')
  for _,b in ipairs(back) do assert(b.world.beta==true,'nothing went out as live after the hop') end
  -- A beta setting unreadable at login and read during a hop: what was read meanwhile belongs to
  -- no known world, so on the first tick back every reading is taken again, as for a change.
  local function journalled(world)
    for k,v in pairs(values) do if k:find('^itemJournal%.%x+$') then
      for _,e in ipairs(json.decode(v).events) do if e[2]==34999 and e[4]==world then return true end end
    end end
    return false
  end
  invs[94]=container(34999,'Synthetic hood'); broken['get:beta']=true
  emit('GameStateChanged',{newState=10}); emit('GameStateChanged',{newState=30}); emit('Draw',{timeDeltaSecs=1.1}); emit('Logic')
  assert(journalled('unknown') and not journalled('beta'),'read at login for no known world')
  emit('GameStateChanged',{newState=37}); broken['get:beta']=nil
  n=#requests; for _=1,3 do emit('Draw',{timeDeltaSecs=1}); emit('ServerLogic'); emit('Logic') end
  assert(#requests==n and not journalled('beta'),'nothing is read or sent during the hop')
  emit('GameStateChanged',{newState=30}); emit('Draw',{timeDeltaSecs=1}); emit('ServerLogic')
  assert(journalled('beta'),'the first tick back reads again for beta')
  invs[94]=nil
  checkbox('beta').options.onChange(nil,nil,'beta',false); pump(120,both)
  -- A bank snapshot collected while the beta setting is unreadable after a known (live) state
  -- must NOT upload as live once the bank closes and the beta setting recovers to live.
  local function bothFull(b) picker(b); return fullPicker(b) end
  bankHeld=nil; invs[95]=nil
  pump(120,bothFull)
  broken['get:beta']=true
  invs[95]=container(995,'Unknown world coins')
  emit('InventoryUpdated',{inv={id=95}}); advance(5)
  invs[95]=nil
  broken['get:beta']=nil
  local recovered=pump(120,bothFull)
  assert(#withBank(recovered)==0,'bank snapshot collected while world was unknown must not upload as live')
  -- Confirm a bank read after recovery to live DOES upload normally.
  invs[95]=container(995,'Live coins'); emit('InventoryUpdated',{inv={id=95}})
  local liveBank=withBank(pump(120,bothFull))
  assert(#liveBank>=1 and liveBank[1].world.beta==false,'live bank uploads once read under known live world')
  config.Inv,Inventory=nil,nil; invs[93]=nil; invs[95]=nil
  pump(30,okReply)
  -- A switch saved on retry says so in both Settings views.
  click('Open in a bigger window'); local sw3=settingsWindow()
  lost.sendSkills=true; checkbox('sendSkills').options.onChange(nil,nil,'sendSkills',false)
  assert(settingsLine("Couldn't save that setting"))
  lost.sendSkills=nil; emit('Draw',{timeDeltaSecs=1.1}); emit('Logic'); emit('Draw',{timeDeltaSecs=1.1}); emit('Logic')
  assert(values.sendSkills==false and settingsLine('Setting saved'),'the hub hears of the retry')
  assert(lineIn(settingsWindow(),'Setting saved'),'and so does the window')
  checkbox('sendSkills').options.onChange(nil,nil,'sendSkills',true); emit('Draw',{timeDeltaSecs=1.1}); emit('Logic')
  -- Reset look shows each view's own target as stored now.
  sw3=settingsWindow()
  local function clickIn(view,label) for _,c in ipairs(view.children) do if c.content==label and c.action then c.action(); return end end; error(label) end
  clickIn(sw3,'Rollable border'); click('Locked fill'); click('Blue'); assert(hubView().picker.value==0x2F80FFFF)
  click('Reset look'); local hubColour,windowColour=hubView().picker.value,sw3.picker.value
  assert(hubColour~=0x2F80FFFF,'the custom fill is gone from the picker')
  click('Locked fill'); assert(hubView().picker.value==hubColour,'the hub picker shows the locked fill')
  clickIn(sw3,'Rollable border'); assert(sw3.picker.value==windowColour,'the window picker shows its own target')
  -- A game window smaller than the settings window rebuilds it to fit, keeping what was typed.
  emit('Draw',{timeDeltaSecs=1.1}); emit('Logic'); sw3=settingsWindow()
  local function fieldIn(view,text) for _,c in ipairs(view.children) do if c.placeholder and c.placeholder:find(text) then return c end end end
  fieldIn(sw3,'key').content='half-pasted'; fieldIn(sw3,'Colour code').content='#12'; fieldIn(sw3,'Look code').content='CP1.half'
  local roomy=root; root=component(nil,{width=sw3.root.width-100,height=sw3.root.height-50}); emit('WindowSizeChanged')
  local fitted=settingsWindow(); assert(fitted~=sw3 and sw3.destroyed and fitted.options.width==root.width,'rebuilt to fit')
  assert(fieldIn(fitted,'key').content=='half-pasted' and fieldIn(fitted,'Colour code').content=='#12'
    and fieldIn(fitted,'Look code').content=='CP1.half','the drafts come back')
  fitted.options.onClose(); emit('Draw',{timeDeltaSecs=1.1}); emit('Logic'); root=roomy
  -- A grid change shows the new look code in both views: the view rebuilt for it never puts the
  -- old generated code back, but keeps a code the player typed there.
  click('Open in a bigger window')
  local oldCode=fieldIn(hubView(),'Look code').content
  checkbox('shadeGrid').options.onChange(nil,nil,'shadeGrid',false); emit('Draw',{timeDeltaSecs=1.1}); emit('Logic')
  local newCode=fieldIn(hubView(),'Look code').content
  assert(newCode~=oldCode,'the hub shows the new code')
  assert(fieldIn(settingsWindow(),'Look code').content==newCode,'so does the rebuilt window')
  fieldIn(settingsWindow(),'Look code').content='CP1.partner'
  checkbox('shadeGrid').options.onChange(nil,nil,'shadeGrid',true); emit('Draw',{timeDeltaSecs=1.1}); emit('Logic')
  assert(fieldIn(hubView(),'Look code').content==oldCode)
  assert(fieldIn(settingsWindow(),'Look code').content=='CP1.partner','a typed code stays')
  settingsWindow().options.onClose(); emit('Draw',{timeDeltaSecs=1.1}); emit('Logic')
  -- Save & connect says who the picker knows the key by.
  key.content='fifth'; save.action(); assert(settingsLine('Checking the connection'),'Save & connect checks at once')
  assert(latest().path=='/api/plugin/v1/status'); answer(latest())
  assert(settingsLine('Key saved, ends ifth%. Connected as Delta'),'Save & connect names the character')
end
-- A Hub build lists one server: no server buttons, and the beta tick starts off.
Plugin.urls={production={}}; values.server=nil
emit('SettingsLayerReady',{component=root}); local hub=views[#views]
for _,c in ipairs(hub.children) do assert(c.content~='production' and not (c.content or ''):find('^Server:'),c.content) end
local betaBox; for _,g in ipairs(hub.groups) do for _,c in ipairs(g.choices) do if c.value=='beta' then betaBox=c end end end
assert(betaBox and betaBox.selected==false and betaBox.text:find('beta world'))
PluginShutdown(); assert(next(handlers)==nil); for _,w in ipairs(windows) do assert(w.destroyed,w.title) end; assert(next(shapes)==nil)
assert(views[#views].destroyed); PluginShutdown()
for _,line in ipairs(logs) do assert(not line:find('synthetic')) end
print('lifecycle tests passed')

