-- Shared PowerShell embedded in both launchers.
local M = {}
M.launcher = [=[
$statusDir=Join-Path $PSScriptRoot 'cloud-status'
New-Item -ItemType Directory -Force -Path $statusDir | Out-Null
$statusFile=Join-Path $statusDir ($id+'.json')
function Test-CloudSavesEnabled {
  $preferenceFile=Join-Path $PSScriptRoot 'cloud-preferences.json'
  if(!(Test-Path -LiteralPath $preferenceFile -PathType Leaf)){return $false}
  try{
    $preferences=Get-Content -LiteralPath $preferenceFile -Raw -Encoding UTF8 | ConvertFrom-Json
    $property=$preferences.PSObject.Properties[$id]
    if($null -eq $property -or $property.Value -isnot [bool] -or !$property.Value){return $false}
    return $true
  }catch{}
  return $false
}
function Set-CloudStatus([string]$state,[string]$message,[object]$details=$null){
  $status=@{version=3;state=$state;message=$message;at=[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()}
  if($null -ne $details){$status.details=$details}
  $json=$status | ConvertTo-Json -Compress -Depth 5
  [IO.File]::WriteAllText($statusFile,$json,[Text.UTF8Encoding]::new($false))
}
function Get-LocalFiles([string]$path){
  if(!$path -or !(Test-Path -LiteralPath $path -PathType Container)){return}
  Get-ChildItem -LiteralPath $path -File -Recurse -Force -ErrorAction Stop
}
function Get-SaveSnapshot {
  $entries=@{}
  foreach($path in $script:cloudSavePaths){
    foreach($file in Get-LocalFiles $path){
      $hash=(Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256 -ErrorAction Stop).Hash
      $entries[$file.FullName]=$hash
    }
  }
  return $entries
}
function Start-SaveSession {
  $script:sessionReady=$false
  $script:pendingUpload=$false
  if(!(Test-CloudSavesEnabled)){return}
  try {
    if(Sync-CloudSaves 'prelaunch'){
      $script:beforePlay=Get-SaveSnapshot
      $script:sessionReady=$true
    }
  }catch{Set-CloudStatus 'error' 'Could not check saves.'}
}
function Finish-SaveSession {
  if(!(Test-CloudSavesEnabled)){return}
  if(!$script:sessionReady){return}
  try {
    $script:afterPlay=Get-SaveSnapshot
    $changed=$script:beforePlay.Count -ne $script:afterPlay.Count
    foreach($path in $script:afterPlay.Keys){
      if($script:afterPlay[$path] -ne $script:beforePlay[$path]){
        $changed=$true
        break
      }
    }
    if($script:pendingUpload -or $changed){
      Sync-CloudSaves 'postgame' | Out-Null
    }
  }catch{Set-CloudStatus 'error' 'Could not sync saves.'}
}
]=]

local fs = require('fs')
local utils = require('utils')
local config = require('phalk_config')
local process = require('phalk_process')
local systemRoot = os.getenv('SystemRoot') or 'C:\\Windows'
local powershell = fs.join(systemRoot, 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe')

function M.initialize(store)
  store.cloudJobs = {}
  store.cloudPreferencesPath = fs.join(store.root, 'cloud-preferences.json')
end

function M.preferences(store)
  return config.readJson(store.cloudPreferencesPath) or {}
end

local function cloudMessage(direction, name)
  if direction == 'check' then return 'Checking local and ' .. name .. ' cloud saves...' end
  if direction == 'upload' then return 'Uploading local saves to ' .. name .. '...' end
  if direction == 'download' then return 'Downloading ' .. name .. ' cloud saves...' end
  return 'Comparing local and ' .. name .. ' cloud saves...'
end

function M.action(store, requestValue)
  local action, name, direction = requestValue.action, requestValue.app_name, requestValue.direction
  if not store.validId(name) then
    if action == 'cloud-status' then return {state='none'} end
    return {error='Invalid ' .. store.name .. ' game ID.'}
  end
  local preferences = M.preferences(store)
  if action == 'cloud-preference' then
    if requestValue.enabled ~= nil then
      if type(requestValue.enabled) ~= 'boolean' then return {error='Invalid cloud saves preference.'} end
      preferences[name] = requestValue.enabled
      if not config.writeJson(store.cloudPreferencesPath, preferences) then return {error='Could not save the cloud saves preference.'} end
    end
    return {ok=true, enabled=preferences[name] == true}
  end
  local jobs = store.cloudJobs
  local job = jobs[name]
  if action == 'cloud-status' then
    if preferences[name] ~= true then return {state='none'} end
    local path = fs.join(store.root, 'cloud-status', name .. '.json')
    local finished = false
    if job then
      if process.poll(job.handle) == nil then
        local pending = config.readJson(path)
        if pending and pending.state == 'syncing' then
          return {state='syncing', message=pending.message or cloudMessage(job.direction, store.name),
            at=pending.at or job.started_at, details=pending.details}
        end
        return {state='syncing', message=cloudMessage(job.direction, store.name), at=job.started_at}
      end
      jobs[name] = nil
      finished = true
    end
    local status = config.readJson(path)
    if not status or not tonumber(status.at) or tonumber(status.version) ~= 3 then return {state='none', enabled=true} end
    if status.state == 'syncing' and (finished or os.time()*1000-tonumber(status.at)>30000) then
      status = {version=3, state='error', message='Cloud sync process ended before reporting completion.', at=os.time()*1000}
      config.writeJson(path, status)
    end
    return {state=status.state, message=status.message, at=status.at, details=status.details}
  end
  local opening = action == 'cloud-open-folder'
  if not opening then
    if preferences[name] ~= true then return {error='Cloud saves are disabled for this game.'} end
    if direction~='auto' and direction~='upload' and direction~='download' and direction~='check' then
      return {error='Invalid cloud sync direction.'}
    end
    local activeJob = store.activeJob
    if activeJob and (activeJob.state=='running' or activeJob.state=='paused') then
      return {error='Wait for the current ' .. store.name .. ' operation to finish.'}
    end
  end
  if job then
    if process.poll(job.handle) == nil then
      if opening then return {error='Wait for the current ' .. store.name .. ' cloud sync to finish.'} end
      return {error='Cloud save sync is already running for this game.'}
    end
    jobs[name] = nil
  end
  if not opening then
    local err = store.checkCloudTools()
    if err then return {error=err} end
  end
  local installed, err = store.installedGames()
  if not installed then return {error=err} end
  local game = installed[name]
  if not store.validCloudGame(game) then return {error='This ' .. store.name .. ' game is not installed.'} end
  if opening and store.name == 'Epic' and (type(game.save_path)~='string' or game.save_path=='') then
    return {error='Epic did not provide a local save folder for this game.'}
  end
  local task = opening and 'save folder opener' or 'cloud sync script'
  if not utils.write_file(store.scriptPath, store.launcher) then
    return {error='Could not prepare the ' .. store.name .. ' ' .. task .. '.'}
  end
  local command = opening and 'open-saves' or 'sync-' .. direction
  local log = process.capture(store.name:lower(),command)
  local handle, spawnError = process.spawn(powershell,
    {'-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',store.scriptPath,command,name}, log)
  if not handle then
    local message = opening and 'Could not open the ' .. store.name .. ' save folder.' or 'Could not start ' .. store.name .. ' cloud sync.'
    return {error=spawnError or message}
  end
  if opening then process.detach(handle); return {ok=true} end
  jobs[name] = {handle=handle, started_at=os.time()*1000, direction=direction}
  return {ok=true, state='syncing', message=cloudMessage(direction, store.name), at=jobs[name].started_at}
end

-- BEGIN FRONTEND
local frontend = [==========[
  const cloudWatches=new Map();
  function cloudProvider(id){
    return [window.PhalkGOG,window.PhalkEpicGames].find(store=>store?.supportsCloudSaves?.(id));
  }
  // Steam renders these fields in its desktop play bar and Big Picture.
  const cloudFields=['bCloudEnabledForAccount','bCloudEnabledForApp','eCloudStatus','nCloudProgressPercent'];
  const cloudState={unknown:0,synced:3,checking:4,outOfSync:5,uploading:6,downloading:7,failed:8,conflict:9};
  function nativeCloudState(status){
    const details=status.details||{};
    switch(status.state){
      case 'syncing': {
        const transfer=details.transfer||details.direction;
        return transfer==='upload'?cloudState.uploading:transfer==='download'?cloudState.downloading:cloudState.checking;
      }
      case 'done':
        if(details.outOfSync)return cloudState.outOfSync;
        if(details.pendingUpload||details.direction==='check'&&details.inSync===false)return cloudState.outOfSync;
        return cloudState.synced;
      case 'error':return cloudState.failed;
      case 'conflict':return cloudState.conflict;
      default:return cloudState.unknown;
    }
  }
  function applyCloudDetails(id,details,fromSteam=true){
    const watch=cloudWatches.get(Number(id)>>>0);
    if(!watch?.fields||!details?.bHasAnyLocalContent)return;
    if(!watch.original)watch.original=Object.fromEntries(cloudFields.map(key=>[key,details[key]]));
    else if(fromSteam)for(const key of cloudFields){
      if(details[key]!==watch.fields[key])watch.original[key]=details[key];
    }
    Object.assign(details,watch.fields);
  }
  function publishCloudDetails(id,watch,status){
    const store=window.appDetailsStore;
    const data=store?.m_mapAppData?.get(id)||store?.m_mapAppData?.get(id|0);
    const current=data?.details;
    const state=status&&nativeCloudState(status);
    const percent=status?.details?.percent;
    watch.fields=status&&status.state!=='unavailable'?{
      bCloudEnabledForAccount:true,bCloudEnabledForApp:true,eCloudStatus:state,
      nCloudProgressPercent:(state===cloudState.uploading||state===cloudState.downloading)&&Number.isFinite(percent)?percent:undefined
    }:null;
    if(!current||typeof store.AppDetailsChanged!=='function')return;
    const next={...current};
    if(watch.fields)applyCloudDetails(id,next,false);
    else if(watch.original){
      Object.assign(next,watch.original);
      watch.original=null;
    }
    if(cloudFields.some(key=>current[key]!==next[key])){
      store.AppDetailsChanged(next);
      refreshPlayBar(id);
    }
  }
  function clearCloudWatch(id){
    const watch=cloudWatches.get(id);
    if(!watch)return;
    cloudWatches.delete(id);
    publishCloudDetails(id,watch,null);
  }
  function restoreCloudPreferences(provider,appIds,preferences,user){
    if(stopped||!provider||!preferences)return;
    const enabled=new Set();
    for(const [name,id] of appIds){
      if(preferences[name]!==true)continue;
      const key=Number(id)>>>0;
      enabled.add(key);
      let watch=cloudWatches.get(key);
      if(watch&&(watch.provider!==provider||watch.user&&watch.user!==user)){
        clearCloudWatch(key);
        watch=null;
      }
      if(!watch){
        watch={provider,until:0,next:0};
        cloudWatches.set(key,watch);
      }
      watch.user=user;
      // Prime Steam's details from the installed library response. The first
      // focused check replaces this placeholder with the actual save state.
      if(!watch.fields&&!watch.unavailable)publishCloudDetails(key,watch,{state:'syncing'});
    }
    for(const [id,watch] of cloudWatches){
      if(watch.provider===provider&&!enabled.has(id))clearCloudWatch(id);
    }
  }
  function pollCloudStatus(running,requestedId){
    const focused=viewedApp();
    const now=Date.now();
    const ids=new Set(running);
    if(requestedId)ids.add(requestedId);
    if(focused>=0x80000000)ids.add(focused);
    for(const [id,watch] of cloudWatches){
      if(!ids.has(id)&&watch.until<=now){
        // Keep the last confirmed details available for the next render,
        // without polling games that are no longer in focus.
        if(!watch.fields&&!watch.unavailable)clearCloudWatch(id);
        else{watch.active=false;watch.running=false;}
      }else ids.add(id);
    }
    for(const id of ids){
      const provider=cloudProvider(id);
      if(!provider){clearCloudWatch(id);continue;}
      let watch=cloudWatches.get(id);
      if(watch?.provider!==provider){
        clearCloudWatch(id);
        watch={provider,until:0,next:0};
        cloudWatches.set(id,watch);
      }
      if(running.has(id)||id===requestedId)watch.until=now+5000;
      if(!watch.active||running.has(id)&&!watch.running)watch.next=0;
      watch.active=true;
      watch.running=running.has(id);
      if(watch.pending||watch.next>now)continue;
      watch.pending=true;
      provider.cloudStatus(id,true).then(status=>{
        if(stopped||cloudWatches.get(id)!==watch)return;
        watch.unavailable=status?.state==='unavailable';
        // A small save can finish between polls. Show the final transfer progress once.
        const transfer=status?.details?.transfer;
        const completedTransfer=status?.state==='done'&&['upload','download'].includes(transfer)&&
          Date.now()-status.at<2000;
        if(completedTransfer&&watch.transferAt!==status.at){
          watch.transferAt=status.at;
          publishCloudDetails(id,watch,{state:'syncing',details:{transfer,percent:100}});
          watch.next=Date.now()+1000;
          watch.until=Date.now()+5000;
          return;
        }
        // A launcher may be rewriting its status file between two polls.
        if(status?.state!=='none'||!watch.fields)publishCloudDetails(id,watch,status);
        const syncing=status?.state==='syncing';
        if(syncing)watch.until=Date.now()+30000;
        watch.next=Date.now()+(syncing||watch.running?0:5000);
      }).catch(()=>{watch.next=Date.now()+5000;}).finally(()=>{watch.pending=false;});
    }
  }
  function refreshNativeCloud(id){
    const key=Number(id)>>>0;
    const watch=cloudWatches.get(key);
    if(watch){
      // Invalidate an older request without briefly removing Steam's cloud fields.
      cloudWatches.set(key,{...watch,next:0,pending:false});
    }
    pollCloudStatus(runningShortcuts(),key);
  }

  function CloudSavesPropertiesPanel({appid}){
    const React=window.SP_REACT,h=React.createElement,ui=useSettingsUI();
    const [status,setStatus]=React.useState(null),[busy,setBusy]=React.useState(false),[folderBusy,setFolderBusy]=React.useState(false),[folderMessage,setFolderMessage]=React.useState(''),[confirm,setConfirm]=React.useState(''),[refreshKey,setRefreshKey]=React.useState(0),[cloudEnabled,setCloudEnabled]=React.useState(null),[preferenceBusy,setPreferenceBusy]=React.useState(false);
    React.useEffect(()=>{
      let active=true,timer;
      async function refresh(){
        const provider=cloudProvider(appid);
        if(!provider){if(active)setStatus({state:'unavailable'});return;}
        try{const enabled=await provider.cloudSavesEnabled(appid);if(active)setCloudEnabled(enabled);}catch{}
        let timeout;
        try{
          const value=await Promise.race([
            provider.cloudStatus(appid),
            new Promise((_,reject)=>{timeout=setTimeout(()=>reject(Error('Cloud status check timed out. Try Refresh status again.')),8000);})
          ]);
          if(!active)return;
          const next=value||{state:'none'};setStatus(next);
          if(next.state==='syncing')timer=setTimeout(refresh,1200);
        }catch(e){if(active)setStatus({state:'error',message:e.message||'Could not check cloud status.'});}
        finally{clearTimeout(timeout);}
      }
      refresh();return()=>{active=false;clearTimeout(timer);};
    },[appid,refreshKey]);
    async function changeCloudEnabled(enabled){
      if(preferenceBusy)return;
      const provider=cloudProvider(appid);
      if(typeof provider?.cloudSavesEnabled!=='function')return;
      const previous=cloudEnabled;setCloudEnabled(enabled);setPreferenceBusy(true);
      if(!enabled){setConfirm('');setStatus({state:'none'});}
      try{
        await provider.cloudSavesEnabled(appid,enabled);
        if(enabled){refreshNativeCloud(appid);setRefreshKey(value=>value+1);}
        else clearCloudWatch(Number(appid)>>>0);
      }
      catch(e){setCloudEnabled(previous);setStatus({state:'error',message:e.message||'Could not save the cloud saves preference.'});}
      finally{setPreferenceBusy(false);}
    }
    async function sync(direction){
      if(busy)return;
      const actionMessage=direction==='check'?'Checking local and cloud saves...':
        direction==='upload'?'Uploading local saves...':direction==='download'?'Downloading cloud saves...':'Comparing local and cloud saves...';
      setBusy(true);setConfirm('');setStatus({state:'syncing',message:actionMessage,at:Date.now()});
      try{
        const provider=cloudProvider(appid);
        if(typeof provider?.syncCloudSaves!=='function')throw Error('Cloud saves are unavailable for this game.');
        await provider.syncCloudSaves(appid,direction);
        refreshNativeCloud(appid);
        setRefreshKey(value=>value+1);
      }catch(e){setStatus({state:'error',message:e.message||String(e)});}
      finally{setBusy(false);}
    }
    async function openFolder(){
      if(folderBusy)return;
      setFolderBusy(true);setFolderMessage('');
      try{
        const provider=cloudProvider(appid);
        if(typeof provider?.openCloudSaveFolder!=='function')throw Error('Could not resolve the local save folder for this game.');
        await provider.openCloudSaveFolder(appid);
        setFolderMessage('Opening local save folder...');
      }catch(e){setFolderMessage(e.message||String(e));}
      finally{setFolderBusy(false);}
    }
    const details=status?.details;
    const providerName=cloudProvider(appid)===window.PhalkGOG?'GOG':'Epic';
    const statusText=status?.message|| (status?.state==='none'?'Select Refresh Cloud Status to check saves.':'Checking saves...');
    const saveDate=(timestamp,count)=>{
      if(count===0)return 'No saves found';
      const date=new Date(Number(timestamp));
      return timestamp!=null&&Number.isFinite(date.getTime())?date.toLocaleString():'Date unavailable';
    };
    const confirmText=confirm==='upload'?'This will upload the local save files and may replace the copies in the store cloud.':
      confirm==='download'?'This will download the cloud save files and may replace local copies. A local backup is saved before downloading.':'';
    return h('div',{style:formStyles.page},
      ui.section('Cloud Saves',
        ui.toggle('Enable cloud saves for this game',cloudEnabled===true,changeCloudEnabled,{disabled:cloudEnabled===null||preferenceBusy}),
        cloudEnabled===true?ui.status(statusText,{role:'status','aria-live':'polite'}):null,
        cloudEnabled===true&&details?h('div',{style:{display:'grid',gap:'4px'}},
          Number.isFinite(Number(details.localFiles))&&details.localFiles!==undefined?ui.status('Files on this PC: '+Number(details.localFiles)):null,
          Number.isFinite(Number(details.cloudFiles))&&details.cloudFiles!==undefined?ui.status('Files in '+providerName+' cloud: '+Number(details.cloudFiles)):null,
          details.remoteSaveGames!==undefined?ui.status('Epic cloud save sets: '+details.remoteSaveGames):null,
          details.direction==='check'&&status.state==='done'?ui.status('Latest local save: '+saveDate(details.localModified,details.localFiles)):null,
          details.direction==='check'&&status.state==='done'?ui.status('Latest cloud save: '+saveDate(details.cloudModified,details.cloudFiles??details.remoteSaveGames)):null):null,
        cloudEnabled===true&&status?.at?ui.status('Last status update: '+new Date(Number(status.at)).toLocaleString()):null,
        cloudEnabled===true&&status?.details?.error?ui.status(String(status.details.error),{role:'alert'}):null,
        h('div',{style:{display:'flex',gap:'10px',flexWrap:'wrap'}},
          ui.button(busy&&status?.message?.startsWith('Checking')?'Checking...':'Refresh Cloud Status',{disabled:!cloudEnabled||busy||status?.state==='syncing',onClick:()=>sync("check")}),
          ui.button(busy?'Starting...':'Sync now',{primary:true,disabled:!cloudEnabled||busy||status?.state==='syncing'||!status||status?.state==='unavailable',onClick:()=>sync('auto')}),
          ui.button('Upload local saves',{disabled:!cloudEnabled||busy||status?.state==='syncing'||!status||status?.state==='unavailable',onClick:()=>setConfirm('upload')}),
          ui.button('Download cloud saves',{disabled:!cloudEnabled||busy||status?.state==='syncing'||!status||status?.state==='unavailable',onClick:()=>setConfirm('download')}),
          ui.button(folderBusy?'Opening...':'Open local save folder',{disabled:folderBusy||status?.state==='unavailable',onClick:openFolder})),
        folderMessage?ui.status(folderMessage,{role:'status'}):null,
        confirm?h('div',{style:{display:'grid',gap:'8px',padding:'12px',border:'1px solid rgba(255,255,255,.18)',borderRadius:'4px'}},
          ui.status(confirmText,{role:'alert'}),
          h('div',{style:{display:'flex',gap:'10px',flexWrap:'wrap'}},
            ui.button(busy?'Working...':confirm==='upload'?'Confirm upload':'Confirm download',{primary:true,disabled:busy,onClick:()=>sync(confirm)}),
            ui.button('Cancel',{disabled:busy,onClick:()=>setConfirm('')}))):null,
        ui.status('Refresh Cloud Status checks the local and cloud save counts and modification dates without changing save files. Automatic sync runs before and after the game.')));
  }

  function supportsCloudSavesApp(appid){
    return !!cloudProvider(Number(appid)>>>0);
  }

  const cloudStatusRows=new WeakMap();
  function localizeCloudProvider(text,id){
    if(typeof text!=='string'||!text.includes('Steam'))return text;
    const watch=cloudWatches.get(Number(id)>>>0);
    if(!watch?.fields)return text;
    if(watch.provider===window.PhalkGOG)return text.replaceAll('Steam','GOG');
    if(watch.provider===window.PhalkEpicGames)return text.replaceAll('Steam','Epic');
    return text;
  }
  function bigPictureCloudLabel(props){
    const children=props?.children;
    // Big Picture renders the service name and localized status as siblings.
    if(!Array.isArray(children)||children.length!==2||typeof children[0]!=='string'||!children[0].endsWith(': ')||
       children[1]?.type!=='span')return props;
    const label=localizeCloudProvider(children[0],viewedApp());
    return label===children[0]?props:{...props,children:[label,children[1]]};
  }
  function cloudStatusRow(type,details){
    if(typeof type!=='function'||details?.eCloudStatus===undefined)return type;
    if(cloudStatusRows.has(type))return cloudStatusRows.get(type);
    const source=String(type);
    if(!source.includes('#AppDetails_SectionTitle_CloudStatus')||!source.includes('strTooltip')){
      cloudStatusRows.set(type,type);
      return type;
    }
    function CloudStatusRow(props){
      const row=type(props);
      const tooltip=row?.props?.strTooltip;
      if(stopped)return row;
      const localized=localizeCloudProvider(tooltip,props.details?.unAppID);
      return localized===tooltip?row:window.SP_REACT.cloneElement(row,{strTooltip:localized});
    }
    cloudStatusRows.set(type,CloudStatusRow);
    return CloudStatusRow;
  }
]==========]
-- END FRONTEND

-- BEGIN FRONTEND
local frontend = [==========[
function createCloudControls(storeName,shortcutName,rpc){
  function requiredName(id){
    const name=shortcutName(id);
    if(!name)throw Error('Cloud saves are only available for '+storeName+' shortcuts managed by this plugin.');
    return name;
  }
  async function cloudStatus(id,includeEmpty=false){
    const name=shortcutName(id);
    if(!name)return null;
    const value=await rpc('cloud-status',{app_name:name},true);
    return value?.state&&(value.state!=='none'||includeEmpty&&value.enabled)?value:null;
  }
  async function cloudSavesEnabled(id,enabled){
    const name=requiredName(id);
    const result=await rpc('cloud-preference',{app_name:name,...(typeof enabled==='boolean'?{enabled}:{})},true);
    if(result?.error)throw Error(result.error);
    return result?.enabled===true;
  }
  function supportsCloudSaves(id){return shortcutName(id)!==undefined;}
  async function syncCloudSaves(id,direction='auto'){
    const name=requiredName(id);
    const result=await rpc('cloud-sync',{app_name:name,direction});
    if(result?.error)throw Error(result.error);
    return result;
  }
  async function openCloudSaveFolder(id){
    const name=requiredName(id);
    const result=await rpc('cloud-open-folder',{app_name:name});
    if(result?.error)throw Error(result.error);
    return result;
  }
  return {cloudStatus,cloudSavesEnabled,syncCloudSaves,openCloudSaveFolder,supportsCloudSaves};
}
]==========]
-- END FRONTEND

return M
