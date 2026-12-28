'use strict';

const icons={logo:'M5 6v12M10 4v10M15 8v12M20 6v10',check:'M5 12l4 4L19 6',play:'M7 4l12 8-12 8z',laptop:'M3 17V5H21V17M2 20H22M3 17H21',shield:'M12 3l8 3v6q0 6-8 10-8-4-8-10V6z M8.5 12l2.2 2.2 4.5-5',message:'M20 15a3 3 0 0 1-3 3H9l-5 3V7a3 3 0 0 1 3-3h10a3 3 0 0 1 3 3z M9 10l2 2 4-4',down:'M5 9l7 7 7-7',export:'M12 16V3M7 8l5-5 5 5M4 14v6h16v-6',add:'M12 5v14M5 12h14',search:'M17 10a7 7 0 1 1-14 0 7 7 0 1 1 14 0M15 15l6 6',ok:'M22 12a10 10 0 1 1-20 0 10 10 0 0 1 20 0M8 12l3 3 5-6',wait:'M22 12a10 10 0 1 1-20 0 10 10 0 0 1 20 0M12 7v5l3 2',pause:'M8 6v12M16 6v12',pending:'M22 12a10 10 0 1 1-20 0 10 10 0 0 1 20 0',copy:'M9 9h11v12H9zM5 15H3V3h11v2',warn:'M22 12a10 10 0 1 1-20 0 10 10 0 0 1 20 0M12 6v7M12 17v.1',arrow:'M4 12h15M13 6l6 6-6 6'};
const I=(key,w=16)=>'<svg viewBox="0 0 24 24" width="'+w+'" height="'+w+'" fill="none" stroke="currentColor" stroke-width="'+(key=='logo'?3:1.85)+'" stroke-linecap="round" stroke-linejoin="round"><path d="'+icons[key]+'"/></svg>';

const $=s=>document.querySelector(s), root=$('#app'), overlay=$('#overlay');
const rpc=(op,fields={})=>window.webkit.messageHandlers.bench.postMessage({op,...fields});
const esc=s=>String(s??'').replace(/[&<>"']/g,c=>({'<':'&lt;','>':'&gt;','&':'&amp;','"':'&quot;',"'":'&#39;'}[c]));
const mark='<div class="mark">'+I('logo',22)+'</div>';
const B=(action,label,style='btn',more='')=>`<button type="button" class="${style}" data-do="${action}" ${more}>${label}</button>`;
const link=(action,label)=>B(action,label,'link');
const uuid=()=>crypto.randomUUID?crypto.randomUUID():'xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx'.replace(/[xy]/g,c=>((Math.random()*16|0)&(c==='x'?15:3)|(c==='x'?0:8)).toString(16));
const when=n=>n?new Date(n).toLocaleString('zh-CN',{hour12:false}):'时间未知';
let env={},run=null,page='setup',selected=0,runs=[],preview=null,ui={},report=null;
let firstBinding=null,previewTarget={},checkingTarget=false,resetNotice='',targetVersion=0;
let sampleReceipt='',active=null,queue=false,epoch=0,loading=false,choices=[],msgTimer,saving=Promise.resolve();
let supplementing=false;
const sheet=document.createElement('style');
sheet.textContent=reportStyle;document.head.appendChild(sheet);
const installed=()=>env.installed&&env.running&&env.ax&&!env.onDiskImage&&!env.desktopIssue;
const hasTarget=()=>installed()&&previewTarget.id&&previewTarget.application&&previewTarget.model&&(previewTarget.mode||previewTarget.general==='true');
const ready=()=>hasTarget()&&!loading&&!checkingTarget&&!busy();
const eligible=t=>!t.issue&&!t.risk&&!started(t)&&t.state==='pending';
const lock=condition=>condition?'disabled':'';
const eventsFor=t=>t.schedule??=[];
function stamp(t,kind,label,reason='',at=Date.now()){eventsFor(t).push({kind,label,reason,at})}
function endWait(t,kind,at=Date.now()){
  for(const w of eventsFor(t))if(w.kind===kind&&w.end==null)w.end=Math.max(w.at,at);
}
function pauseTasks(why){
  if(!run)return;
  const now=Date.now();
  run.pausedAt=now;run.pauseReason=why;
  for(const t of run.tasks.filter(eligible)){
    if(!eventsFor(t).some(x=>x.kind==='pause'&&!x.end))stamp(t,'pause','暂停发题',why,now);
    endWait(t,'throttle',now);
  }
}
function needTarget(){
  if(env.onDiskImage)return '请退出此副本，将 BuddyBench 拖到「应用程序」后从那里打开。';
  if(env.desktopIssue)return env.desktopIssue;
  if(!env.installed)return '请先安装 WorkBuddy 并登录。';
  if(!env.running)return '请打开 WorkBuddy，在客户端登录并核对店铺授权。';
  if(!env.ax)return '开启辅助功能后，返回这里核对应用、模式和模型。';
  if(checkingTarget)return '正在核对 WorkBuddy 窗口…';
  if(!hasTarget())return '请在 WorkBuddy 展开侧栏，打开空白任务并选好应用、模式和模型，再重新检查。';
  return '';
}
const savedEnvironment=()=>run?.target||run?.tasks.find(t=>t.session&&t.environment?.application)?.environment;
const baselineMode=()=>run?.startedAt?(run.target?.mode??run.tasks.find(t=>t.session&&!t.mode&&t.environment?.mode)?.environment.mode):undefined;
function modeProblem(){
  const bad=previewTarget.unavailable;
  if(!bad?.length||!run)return '';
  const unavailable=new Set(bad);
  const rows=run.tasks.filter(t=>eligible(t)&&unavailable.has(t.mode||''));
  if(!rows.length)return '';
  const row=rows[0],label=row.mode||baselineMode()||previewTarget.mode;
  const choices=previewTarget.availableModes?.join('、');
  return (row.row||'第 '+(run.tasks.indexOf(row)+1)+' 题')+(rows.length>1?'等 '+rows.length+' 行':'')+
    '的工作模式「'+label+'」无法唯一匹配。'+(choices?'当前可选「'+choices+'」。':'当前应用没有可选模式。')+
    '请切到对应应用，或修正题表的「工作模式」列。';
}
// Pre-account versions still have an exact question, group and session. Read
// that receipt before resuming. Never infer the old account from a new send.
async function resumeProblem(batch){
  const t=batch?.tasks.find(t=>t.session&&t.result&&t.environment&&!t.bindingIssue);
  if(!batch?.startedAt||!t||t.result.account||!t.environment.groupID)return '';
  const hint='无法核实原批账号和分组。请检查 WorkBuddy 登录状态并核对原会话。';
  try{
    const receipt=await rpc('scan',{taskID:t.id,text:t.question,since:t.since,id:t.session});
    const r=receipt?.[0];
    if(receipt?.length!==1||!r?.account||!r.groupVerified||r.groupID!==t.environment.groupID||
       r.groupName!==t.environment.group||r.session!==t.session||r.writeSuspected||
       ['modeID','applicationID','permissionMode','configuredModel'].some(k=>r[k]!==t.result[k]))return hint;
    if(batch.tasks.some(u=>u.result?.account&&u.result.account!==r.account))return hint;
    t.result.account=r.account;
    return '';
  }catch{return hint}
}
async function readEnvironment(){
  const before=previewTarget,version=++targetVersion,info=await rpc('env');
  if(version!==targetVersion)return;
  env=info;
  if(env.ax)resetNotice='';
  if(!env.running)sampleReceipt='';
  const redraw=()=>{if(page==='setup'||!root.childNodes.length)draw();updateReady()};
  if(busy()||page!=='setup'&&!$('#agree')){if(!busy())draw();return}
  checkingTarget=!!installed();previewTarget={};redraw();
  if(!checkingTarget){if($('#agree'))$('#agree').checked=false;return}
  const batch=run, modes=[...new Set((batch?.tasks||[]).filter(eligible).map(t=>t.mode||''))];
  const target=await rpc('previewTarget',{modes,baseline:baselineMode()??null});
  if(targetVersion!==version||busy()||batch!==run)return;
  const bindingProblem=$('#agree')&&target?.id?await resumeProblem(batch):'';
  if(targetVersion!==version||busy()||batch!==run)return;
  checkingTarget=false;previewTarget={...target,bindingProblem};
  if($('#agree')&&(['application','mode','model'].some(k=>before[k]!==previewTarget[k])||
     bindingProblem||before.bindingProblem||modeProblem()||before.unavailable?.length||
     JSON.stringify(before.availableModes)!==JSON.stringify(previewTarget.availableModes)))$('#agree').checked=false;
  redraw();
}
window.refreshEnv=()=>guard(readEnvironment);
function controls(){
  if(!run)return '';
  const pending=run.tasks.some(eligible),waiting=run.tasks.find(t=>t.state==='waiting'||t.state==='match'||t.state==='uncertain');
  if(supplementing)return '<span class="warn">正在核对记录…</span>';
  if(queue||live.size||active)return (active?B('current','查看待核对题','btn'):queue?B('pause',I('pause')+'暂停'):'<small>继续收集已发题目</small>')+B('stop','停止','btn danger');
  if(waiting)return B('attention','核对第 '+(run.tasks.indexOf(waiting)+1)+' 题','btn primary')+(pending?B('stop','停止','btn danger'):'');
  if(!run.stoppedAt&&pending)return B('start',run.startedAt?'继续发题':'开始评测','btn primary')+(run.startedAt?B('stop','停止','btn danger'):'');
  if(run.sample)return B('sample','再次试跑');
  return run.tasks.some(t=>t.session)?B('supplementAll','补查记录'):'';
}
function header(){
  const setup=page==='setup',locked=busy()||loading;
  const title=setup?'开始评测':run.name;
  return `<header>${mark}<div class=name>BuddyBench${env.benchVersion?` <small title="构建 ${esc(env.benchBuild)}">${esc(env.benchVersion)}</small>`:''}</div><div class=line></div><b class=batch-title title="${esc(title)}">${esc(title)}</b>
    <span class=grow></span>${!setup?controls():''}
    ${!locked&&run?.sample&&run.returnID?B('returnBatch','返回原题集','link'):''}
    ${setup&&run?.startedAt?B('desk','返回报告','link'):''}
    ${!locked&&!setup?B('setup','连接','link')+B('import','导入题集','link'):''}
    ${!locked?B('history','本机记录','link'):''}
    ${!setup?B('export',I('export')+'导出报告','btn',lock(loading)):''}</header>`;
}
function setup(){
  const imported=run&&!run.sample&&!run.startedAt,rows=imported?run.tasks:[];
  const todo=rows.filter(eligible).length,bad=rows.filter(t=>t.issue).length,risk=rows.filter(t=>t.risk&&!t.issue).length;
  const step=(ok,ico,label,hint,action,optional=false)=>`<div class="step"><span class="symbol ${ok?'ok':optional?'':'attention'}">${I(ok?'check':ico,20)}</span>
    <div class="grow"><h3>${esc(label)}</h3><p>${esc(hint)}</p></div>${action}</div>`;
  const verified=!!sampleReceipt;
  const place=env.benchInstalled?'应用程序 / BuddyBench.app':env.onDiskImage?'请先拖入「应用程序」并从那里打开':'当前副本位于「应用程序」以外';
  const target=hasTarget()?[previewTarget.application,previewTarget.mode,previewTarget.model].filter(Boolean).join(' · '):'待核对';
  const modeError=imported&&hasTarget()?modeProblem():'';
  const note=needTarget()||modeError||(!todo&&imported?'没有可自动运行的题，请核对原行并更换文件。':'');
  const settings=env.onDiskImage?'':env.ax?'<b class=green>已就绪</b>':B('settings','前往设置 ↗','btn primary');
  return `<div class="setup"><div class="welcome">
    <div class="row"><h2 class=grow>连接 WorkBuddy</h2>${B('refresh',checkingTarget?'检查中…':'重新检查','link',lock(checkingTarget))}</div>
    ${step(!env.onDiskImage&&env.benchInstalled,'laptop','安装位置',place,env.benchInstalled?'<b class=green>已安装</b>':env.onDiskImage?'<b class=warn>需安装</b>':B('locate','查看副本','link'))}
    ${step(env.running,'laptop',env.running?'WorkBuddy 已打开':env.installed?'打开 WorkBuddy':'安装 WorkBuddy',
      env.running?'请在客户端核实本人登录和店铺授权':'安装后由本人登录并授权店铺',env.running?B('open','打开客户端','link'):env.installed?B('open','打开 WorkBuddy'):B('install','官方下载 ↗'))}
    ${step(env.ax,'shield','允许使用辅助功能','仅向 WorkBuddy 窗口后台发题，可切到其他应用。',settings)}
    ${!env.onDiskImage&&!env.ax?`<details class="accessHelp"><summary>开关已开，仍未就绪？</summary><p>请确认「隐私与安全性 → 辅助功能」中是当前副本，移除同名旧条目后重新添加。</p>${link('locate','查看当前副本')}　${link('resetAX','重置本应用授权')}</details>`:''}
    ${resetNotice?`<p class=warn>${esc(resetNotice)}</p>`:''}
    ${step(verified,'wait','试跑一题',verified?'已取得「连接成功」回执。':'可选，使用本人模型额度。',B('sample',verified?'再次试跑':'试跑','btn',lock(!ready())),true)}
    </div><div class="dataset"><div class="row"><h2 class=grow>本批题集</h2>${imported?B('import','更换文件','link',lock(loading)):link('template','下载样表')}</div>
    ${imported?`<div class="filename row"><span class="symbol ok">${I('check',19)}</span><div><h3>${esc(run.name)}</h3><p>${rows.length} 道题 · 已保留在本机</p></div></div>
      <div class="fact">题目检查<b class="${modeError?'warn':'green'}">${modeError?'需核对工作模式':todo+' 题可运行'}</b></div>
      ${risk||bad?`<div class="fact warn">${bad} 行需修正 · ${risk} 行需核对${link('review','核对原行')}</div>`:''}
      <div class="fact">应用与模型<b>${esc(target)}</b></div>
      <div class="fact">并行上限<b>${effective()} 题 · 开始前可调整</b></div>`:
    `<div class="pick-box">${I('add',30)}<h3>选择本机题集</h3><p>Excel (.xlsx)、CSV、JSONL 或 JSON<br>最多 2,000 题 · 10 MB</p>${B('import',loading?'读取中…':'导入题集','btn primary',lock(loading))}</div>`}
    ${note?`<p class="callout">${esc(note)}</p>`:''}
    ${imported?`<div class="row lower">${link('review','查看原题')}<span class=grow></span>${B('start','开始评测','btn primary',lock(!ready()||!todo||!!modeError))}</div>`:''}
    </div></div>`;
}
function queueInfo(){
  if(run.sample)return `<span class="spacer ${run.tasks[0].state==='done'?'good':'amber'}">${esc(run.tasks[0].hint||(run.tasks[0].state==='done'?'连接成功 · 仅验证发题和回复':'独立试跑'))}</span>`;
  const inFlight=run.tasks.filter(t=>t.state==='running'&&t.session&&t.result?.state==='running'&&!t.bindingIssue).length;
  const confirming=run.tasks.filter(t=>t.state==='sending'||(t.state==='running'&&!t.session)).length;
  const count=run.tasks.filter(t=>t.state==='failed'||t.state==='done').length;
  const total=run.tasks.filter(t=>t.planned??!['invalid','skip'].includes(t.state)).length;
  const backoff=run.backoffUntil>Date.now()?` · 限流至 ${when(run.backoffUntil)}`:'';
  return `<span class="spacer dim">${queue||live.size||pendingCount()?`已结束 ${count}/${total} · 运行中 ${inFlight}${confirming?' · 待核实 '+confirming:''} · 排队中 ${pendingCount()} · 上限 ${effective()} 题${backoff}`:esc(when(run.startedAt))}
    ${!queue&&run.pauseReason&&pendingCount()?' · '+esc(run.pauseReason):''}</span>`;
}
// Several receipts can arrive in a single turn of the event loop. Coalesce
// presentation only. Every transition still goes through the durable save.
let repaint;
function drawProgress(){
  if(!queue||run.tasks.length<20){draw();return}
  repaint??=setTimeout(()=>guard(()=>draw()),160);
}
function draw(reset=false){
  clearTimeout(repaint);repaint=undefined;
  const scroll=reset?0:$('#report')?.scrollTop||0,field=document.activeElement,query=field?.dataset?.q,start=field?.selectionStart;
  const expanded=reset?[]:[...document.querySelectorAll('#report details')].map(el=>el.open);
  root.innerHTML=header()+(page==='setup'?setup():'<div id="report" class="bb"></div>');
  report=null;
  if(page==='setup')return;
  report=mountReport($('#report'),run,ui,{live:queue||live.size>0,scroll,queueInfo,select:q=>{selected=run.tasks.indexOf(q.t)},
    helper:q=>helper(q.t),questionActions:q=>q.t.session&&!busy()&&finished(q.t)?B('supplement','核对原会话','txt'):'',
    answerHTML,copy:()=>B('copyA',I('copy')+'复制回答','txt'),canEdit:!busy(),
    changed:()=>guard(save),relabel:()=>draw()});
  if(expanded.length){
    document.querySelectorAll('#report details').forEach((el,i)=>{if(i<expanded.length)el.open=expanded[i]});
    $('#report').scrollTop=scroll;
  }
  if(query){const input=$('[data-q]');input?.focus({preventScroll:true});input?.setSelectionRange(start,start)}
}
function select(i){
  if(!run?.tasks[i])return;
  selected=i;page='desk';ui={tab:'tasks',section:'timeline',question:i+1,step:-1};draw(true);
}
function openRun(obj){
  clearReaders();firstBinding=null;run=obj;
  ui={};selected=0;page=run.startedAt||run.tasks.some(started)?'desk':'setup';
  for(const t of run.tasks){
    if(!finished(t)&&started(t)){
      t.noResend=true;t.state='uncertain';t.hint='上次核对已中断，请先核对原会话。本题不会自动重发。';
    }else if(t.state==='check')t.state='pending';
  }
  if(run.startedAt&&run.tasks.some(eligible)&&!run.stoppedAt)pauseTasks('本批已暂停，核对环境后继续');
  draw(true);
}
const finished=t=>['done','failed','skip','stopped','invalid'].includes(t.state);
const started=t=>!!t.since;
// The native window is a single writer. Each verified session has its own
// reader, timer and lifetime. Only rows awaiting attention use "active".
const live=new Map(), caps=[1,2,4,8,100];
let launchReceipts=0, rampAllowed=false;
const stages=[8,16,32,64,100];
function acknowledgeCapacity(t){
  if(!rampAllowed||!queue||!t.session||!t.result?.groupVerified||t.bindingIssue||t.limitedAt)return;
  launchReceipts++;
  const current=effective(),next=stages[stages.indexOf(current)+1];
  if(current>=run.limit||!next||launchReceipts<current)return;
  run.effectiveLimit=Math.min(next,run.limit);
  stamp(t,'config','提高并行上限',current+' → '+run.effectiveLimit+' 题，本轮已核实 '+launchReceipts+' 个会话');
}
let pumping=false, wake, pendingPump=false,confirmingStop=false;
const cap=n=>caps.includes(n)?n:8;
const busy=()=>queue||!!active||live.size>0||supplementing;
const focusJob=()=>run?.tasks.find(t=>t.id===active)||[...live.values()].find(j=>!j.t.session)?.t||live.values().next().value?.t;
const batchName=()=> '评测-'+run.id.replace(/-/g,'').slice(0,10).toUpperCase();
const pendingCount=()=>run.tasks.filter(t=>!started(t)&&t.state==='pending').length;
const effective=()=>Number.isInteger(run.effectiveLimit)&&run.effectiveLimit>0?Math.min(cap(run.limit),run.effectiveLimit):cap(run.limit);
const resumeCap=()=>run.limit===100&&run.effectiveLimit>8&&!run.rateCount?100:caps.filter(c=>c<=effective()).at(-1)||1;
function clearReaders(){
  for(const j of live.values())clearTimeout(j.timer);
  live.clear();clearTimeout(wake);pendingPump=false;epoch++;
  active=null;choices=[];queue=false;
}
function detach(t){
  clearTimeout(live.get(t.id)?.timer);live.delete(t.id);
  if(active===t.id){active=null;choices=[]}
}
function toast(msg){clearTimeout(msgTimer);$('#toast').textContent=msg;msgTimer=setTimeout(()=>$('#toast').textContent='',4500)}
function closeModal(){
  if($('#agree'))checkingTarget=false;
  overlay.innerHTML='';
  if(confirmingStop){
    confirmingStop=false;
    if(queue)queueMicrotask(()=>guard(next));
  }
}
function dialog(title,content,actions=''){
  overlay.innerHTML=`<div class="modal"><div class="panel" role="dialog" aria-modal="true" aria-label="${esc(title)}"><h2>${esc(title)}</h2>${content}<footer>${B('close','取消')}${actions}</footer></div></div>`;
  overlay.querySelector('button')?.focus({preventScroll:true});
}
function fail(e){
  for(const t of run?.tasks||[])if(started(t)&&!finished(t)&&live.has(t.id)){
    t.noResend=true;t.state='uncertain';t.hint='结果未能保存或确认，请回到原会话核对。';
  }
  clearReaders();
  rpc('cancel').catch(()=>{});
  if(run)draw();
  checkingTarget=false;
  dialog('操作已暂停',`<p>${esc(e?.message||e)}</p><p class="soft">已发出的题目请先在 WorkBuddy 核对，避免重复发送。</p>`);
}
const guard=fn=>Promise.resolve().then(fn).catch(fail);
// Keep a single writer. A caller waiting to submit always awaits a durable
// snapshot including its own state. Several readers can share a queued write.
let pendingWrite=null, rowBase=null;
async function persist(batch){
  if(!env.rowUpdates||!queue||batch!==run||batch.limit!==100){
    rowBase=null;
    return rpc('save',{run:JSON.parse(JSON.stringify(batch))});
  }
  const {tasks,...header}=batch;
  const encoded=tasks.map(t=>JSON.stringify(t));
  const base=rowBase;
  rowBase=null;
  if(base?.batch===batch&&base.encoded.length===tasks.length){
    const edits=[];
    for(let i=0;i<encoded.length;i++)if(encoded[i]!==base.encoded[i])edits.push(JSON.parse(encoded[i]));
    await rpc('saveRows',{run:JSON.parse(JSON.stringify(header)),count:tasks.length,edits});
  }else await rpc('save',{run:JSON.parse(JSON.stringify(batch))});
  rowBase={batch,encoded};
}
function save(){
  if(!run)return Promise.resolve();
  if(pendingWrite?.batch===run)return pendingWrite.promise;
  const work={batch:run};
  pendingWrite=work;
  work.promise=saving=saving.catch(()=>{}).then(()=>{
    if(pendingWrite===work)pendingWrite=null;
    return persist(work.batch);
  });
  return saving;
}
// Only presentation markup is created here. Every cell originates as plain text.
function answerHTML(s) {
  const lines=s.split(/\r?\n/), out=[], buffer=[];
  const bold=text=>esc(text).replace(/\*\*([^*\n]+)\*\*/g,'<b>$1</b>');
  const cells=line=>line.trim().replace(/^\||\|$/g,'').split('|').map(c=>c.trim());
  const tr=(line,k)=>'<tr>'+cells(line).map(c=>'<'+k+'>'+bold(c)+'</'+k+'>').join('')+'</tr>';
  const flush=()=>{
    const text=buffer.join('\n').trim();
    buffer.length=0;
    if(text)out.push('<div class="answerText">'+bold(text)+'</div>');
  };
  for(let i=0;i<lines.length;i++) {
    if(lines[i].includes('|')&&lines[i+1]?.includes('|')&&cells(lines[i+1]).every(c=>/^:?-{3,}:?$/.test(c))) {
      flush();
      let t='<div class="scroll"><table>'+tr(lines[i],'th'); i++;
      while(i+1<lines.length&&lines[i+1].includes('|'))t+=tr(lines[++i],'td');
      out.push(t+'</table></div>');
    } else buffer.push(lines[i]);
  }
  flush();
  return out.join('');
}
function helper(t){
  const current=t.id===active, review=!queue&&(!active||current)&&(!live.size||current);
  let hint=t.issue||t.hint||t.result?.error||'',actions='';
  if(t.state==='pending'&&t.risk)hint=t.risk;
  if(t.state==='match'&&t.noResend&&!hint)hint='正在核对已发出的题目，请勿重复发送。';
  if(t.state==='check'&&current){
    hint=(t.risk||'本题需要核对。')+' 本题不会自动发送，请跳过本题。';
    actions=link('skip','跳过本题');
  }
  if(['match','uncertain','waiting','running'].includes(t.state)){
    if(t.state==='match'&&!t.session&&!t.noResend&&!choices.length){
      if(!hint)hint='未找到与原题匹配的新会话，请在 WorkBuddy 核对。';
    }
    if(!hint)hint=t.state==='running'?'正在读取本次会话，等待 WorkBuddy 完成本题。':'请在 WorkBuddy 核对当前任务。';
    actions+=B('open','打开 WorkBuddy');
    if(review)actions+=B('recheck','核对结果','btn primary');
    if(current&&choices.length)actions+=choices.map((c,i)=>B('choose',`<span>关联 ${esc(when(c.startedAt))} · ${esc(c.mode||c.model||'新任务')}</span><small>${esc(c.session.slice(0,8))}</small>`,'picker','data-index="'+i+'"')).join('');

  }
  if(t.state==='pending'&&!busy()&&!run.startedAt)actions+=link('skip','跳过本题');
  if(eligible(t)&&run.startedAt&&!run.stoppedAt&&hint&&!busy()){
    if(hint.includes('前台控件与工作模式不符'))hint='本题尚未发送。继续时会重新核对并切换到「'+(t.mode||baselineMode()||'原工作模式')+'」。';
    actions+=link('open','打开 WorkBuddy')+B('start','继续发题','btn primary');
  }
  if(active&&active!==t.id)actions+=link('current','回到当前题');
  if(t.state==='sending')hint='正在核对工作模式并发送原题，请勿操作 WorkBuddy。';
  if(t.state==='failed'&&started(t)&&!t.session&&!busy())actions+=link('recheck','重新查找结果');
  return (hint?`<div class="notice ${['running','sending'].includes(t.state)?'info':''}">${esc(hint)}${actions?'<div class=actions>'+actions+'</div>':''}</div>`:actions?'<div class=actions>'+actions+'</div>':'');
}
async function pick(){
  if(busy()||loading)return;
  closeModal();loading=true;draw();
  try{
    const data=await rpc('import');
    if(!data)return;
    if(!data.rows?.some(t=>!t.issue)){
      const invalid=(data.rows||[]).map(t=>esc(t.row)+'　'+esc(t.issue)).join('<br>');
      dialog('没有可运行的题目','<div class=limited>'+(invalid||'请检查文件中是否有问题列和题目。')+'</div>',link('template','下载样表'));
      return;
    }
    preview=data;
    await accept();
  }catch(e){dialog('未能导入',`<p>${esc(e.message||e)}</p>`,link('template','下载样表'))}
  finally{loading=false;draw();updateReady()}
}
async function accept(sample=false){
  if(busy())return;
  closeModal();
  const input=sample?{name:'首次连接 · 试跑',rows:[{row:'试跑',title:'连接测试',question:env.sample,expected:'连接成功',risk:'',mode:'',issue:''}]}:preview;
  if(!input)return;
  const previous=run;
  if(sample)sampleReceipt='';
  openRun({id:uuid(),name:input.name,sample,returnID:sample?(previous?.sample?previous.returnID:previous?.id):null,
    createdAt:Date.now(),limit:sample?1:8,tasks:input.rows.map((t,i)=>({...t,number:i+1,id:uuid(),state:t.issue?'invalid':'pending'}))});
  preview=null;
  await save();draw(true);
  if(!sample&&(!installed()||!run.tasks.some(eligible))){await readEnvironment();return}
  await start(true);
}
function reviewRows(){
  const rows=run.tasks.map((t,i)=>`<details><summary><span class="cuts">${esc(t.row||'第 '+(i+1)+' 题')}　${esc(t.title||t.question)}</span>
    <small class="${t.issue||t.risk?'warn':''}">${t.issue?'需修正':t.risk?'需核对':t.state==='skip'?'已跳过':started(t)?'已处理':esc(t.mode||'当前模式')}</small></summary>
    <div class=question><div class=plain>${esc(t.question||'题目缺失')}</div><small>${esc([t.mode,t.merchant,t.store,...(t.intents||[])].filter(Boolean).join(' · '))}</small>
    ${t.issue||t.risk?`<div class=warn>${esc(t.issue||t.risk)}</div>`:''}</div></details>`);
  return `<div class="reviewList">${rows.join('')}</div>`;
}
function changeReason(){
  if(!run?.startedAt||!hasTarget())return '';
  const prior=savedEnvironment();
  if(previewTarget.bindingProblem)return previewTarget.bindingProblem;
  if(!prior)return '';
  return prior.application!==previewTarget.application||modelKey(prior.model)!==modelKey(previewTarget.model)
    ?'请还原原批设置后再继续。原设置为 '+[prior.application,prior.mode,prior.model].filter(Boolean).join(' · '):'';
}
function updateReady(){
  if(!$('#agree'))return;
  const mismatch=modeProblem(),problem=needTarget()||changeReason()||mismatch,ok=!problem;
  $('#access').className='state '+(ok?'green':'warn');
  $('#access').textContent=checkingTarget?'核对中…':ok?'目标已核实':'目标待核实';
  $('#needAccess').hidden=ok;
  const settings=!env.onDiskImage&&!env.ax?link('settings','前往设置')+'　':'';
  $('#needAccess').innerHTML=esc(problem)+' '+(checkingTarget?'':settings+link('refresh','重新检查'));
  const fallback=baselineMode()||previewTarget.mode||'通用';
  const modes=[...new Set(run.tasks.filter(eligible).map(t=>t.mode||fallback))];
  const names=modes.slice(0,5).join('、')+(modes.length>5?' 等 '+modes.length+' 种':'');
  const auto=ok&&previewTarget.mode&&modes.some(s=>!modeParts(s).includes(previewTarget.mode));
  $('.modeLine').textContent=[previewTarget.application,auto?'按题自动切换至 '+names:names,previewTarget.model].filter(Boolean).join(' · ');
  $('#planCount').textContent=mismatch?'工作模式待核对':run.tasks.filter(eligible).length+(ok?' 题可运行':' 题待核对');
  const access=run.tasks.find(t=>t.result?.account)?.result.account;
  $('#accountLabel').textContent=access?'上次为 '+access:'待核实';
  const go=$('[data-do=launch]');
  go.disabled=!ready()||!ok||!$('#agree').checked||!run.tasks.some(eligible);
}
async function start(imported=false){
  if(!run||busy()||loading&&!imported||run.stoppedAt)return;
  const uncertain=run.tasks.findIndex(t=>started(t)&&!finished(t));
  if(uncertain>=0){select(uncertain);toast('请先核对上次发送的结果。');return}
  const todo=run.tasks.filter(eligible);
  if(!todo.length){actions.review();return}
  const risk=run.tasks.filter(t=>t.risk&&!t.issue&&t.state==='pending').length;
  const bad=run.tasks.filter(t=>t.issue).length;
  const n=run.sample?'试跑一题':(run.startedAt?'继续评测':'开始评测')+' · '+todo.length+' 题';
  dialog(n,`<div id=access></div><p class="sub modeLine"></p>
    <div id=needAccess class=notice hidden></div>
    <p class="sub">运行账号 · <span id=accountLabel>待核实</span> · 店铺权限以实际回执为准</p>
    <div id=caps ${run.sample?'hidden':''}>
      <div class="row upper"><h3 class=grow>同时运行上限</h3><div class=segment role=radiogroup aria-label="同时运行上限">${caps.map(n=>`<label><input type=radio name=cap value="${n}" ${n===resumeCap()?'checked':''}><span>${n} 题</span></label>`).join('')}</div></div>
      <p class=sub>可切到其他应用。请勿隐藏、最小化或同时操作 WorkBuddy。100 题档从 8 题逐步提高，实际并发取决于客户端和限流。</p>
    </div>
    <div class="row reviewTop"><b class=grow><span id=planCount>${todo.length} 题待核对</span>${bad?' · '+bad+' 行需修正':''}${risk?' · '+risk+' 行需核对':''}</b><small>${esc(batchName())}</small></div>
    ${reviewRows()}${risk||bad?`<p class="mini warn">本次将跳过 ${risk+bad} 行，保留原行与原因。需修改时请取消并重导。</p>`:''}
    <div class=checks><label><input type=checkbox id=agree>${risk||bad?'同意跳过以上行。':''}已核对题目、账号和店铺，同意后台发题并使用本人模型额度</label></div>`,
    B('launch',run.sample?'发送试跑题':run.startedAt?'继续发题':'开始评测','btn primary','disabled'));
  $('.panel').classList.add('startPanel');
  await readEnvironment();
}
async function launch(){
  if(!$('#agree')?.checked||!ready()||changeReason()||modeProblem()||!run.tasks.some(eligible))return;
  const now=Date.now(),old=run.effectiveLimit;
  run.limit=run.sample?1:cap(Number($('[name=cap]:checked')?.value));
  launchReceipts=0;rampAllowed=run.limit===100;
  run.effectiveLimit=Math.min(8,run.limit);
  const first=!run.startedAt;
  run.startedAt??=now;delete run.endedAt;delete run.pausedAt;delete run.pauseReason;
  run.clientVersion??=env.version;
  const {application,mode,model,id}=previewTarget;
  run.target??={application,mode:baselineMode()??mode,model};
  closeModal();
  page='desk';ui={};queue=true;
  const token=++epoch;
  firstBinding=run.tasks.find(t=>t.environment&&t.result&&t.session&&!t.bindingIssue)?.result||null;
  const items=[];
  for(const t of run.tasks){
    if(t.risk&&!started(t)&&t.state==='pending'){t.state='skip';t.hint=t.risk}
    if(first)t.planned=eligible(t);
    if(!eligible(t))continue;
    if(!t.queuedAt){t.queuedAt=now;stamp(t,'queue','入队','并行上限 '+run.limit+' 题'+(rampAllowed?'，从 8 题起步':''),now)}
    else{
      endWait(t,'pause',now);stamp(t,'resume','继续发题','已核对原设置',now);
      if(run.backoffUntil>now)stamp(t,'throttle','限流等待','仍在冷却期',now);
      if(old&&old!==run.limit)stamp(t,'config','调整上限',old+' → '+run.limit,now);
    }
    items.push({id:t.id,q:t.question,mode:t.mode||''});
  }
  draw(true);await save();
  if(token!==epoch||!queue)return;
  try{await rpc('authorizeBatch',{items,selection:id})}
  catch(err){
    if(token!==epoch)return;
    queue=false;pauseTasks(String(err?.message||err));await save();draw();toast(run.pauseReason);return;
  }
  if(token===epoch&&queue)await next();
}
// Revoking future sends leaves existing session readers intact. No WorkBuddy
// permission dialog, draft, or submitted request is automatically confirmed.
function release(attention=false){
  if(queue&&attention&&pendingCount())pauseTasks('等待本人核对');
  queue=false;clearTimeout(wake);
  const interrupt=attention&&[...live.values()].some(j=>j.t.state==='sending');
  return rpc('release',{attention,interrupt});
}
const modelKey=v=>String(v||'').normalize('NFKC').toLowerCase().replace(/[-_\s]+/g,'');
const modeParts=v=>String(v||'').split(/[·/｜|]/).map(s=>s.trim()).filter(Boolean);
function bindingIssue(t,r){
  const choice=t.environment;
  const actual=modeParts(r.mode);
  if(modeParts(t.mode).some(k=>!actual.includes(k)))return '本次会话与题目指定的工作模式不符。';
  if(!choice)return '未取得发题时的应用、模式与模型。';
  if(choice.group&&(!r.groupVerified||r.groupID!==choice.groupID||r.groupName!==choice.group))
    return '未能核实本批会话的分组。';
  if(choice.mode&&(!r.modeID||!r.applicationID||!actual.includes(choice.mode)||!actual.includes(choice.application)))
    return '本次会话未能核实发题时的应用和工作模式。';
  if(!choice.model||modelKey(choice.model)!==modelKey(r.configuredModel))
    return '本次会话模型与发题时选择的模型不符或无法核实。';
  if(firstBinding&&firstBinding.account!==r.account)return '运行账号已变化或无法核实。';
  if(!r.permissionMode||firstBinding&&['applicationID','permissionMode','configuredModel'].some(key=>
      (r[key]||'')!==(firstBinding[key]||'')))
    return '本次会话的应用、模型或权限设置已变化或无法核实。';
  // Different modes are allowed only when requested. A mode's ID must
  // stay stable even when another mode occurs between the two rows.
  const prior=run.tasks.find(u=>u!==t&&u.environment&&u.environment.mode===choice.mode&&
    u.session&&u.result&&!u.bindingIssue);
  if(prior&&prior.result.modeID!==r.modeID)return '同名工作模式的标识发生变化。';
  return '';
}
function reader(t,from=t.since){
  const j={t,from,ready:false,reading:false,timer:null};
  live.set(t.id,j);
  return j;
}
// A bound turn can outlive the original 30-minute timeout. Credit each
// observed tool start and its first receipt once, using local observation
// time. Polls, refreshed duration fields, reordered events and partial
// re-reads of the same transcript are not progress.
function observeTurn(j,r){
  const {t}=j;
  if(!t.environment?.groupID||!r.groupVerified||r.groupID!==t.environment.groupID||
     r.session!==t.session||r.state!=='running')return;
  const seen=j.proofs??=new Set(),before=seen.size;
  for(const e of r.events||[]){
    if(e.kind!=='tool'||!e.id||!['调用记录','调用记录与首轮统计'].includes(e.source))continue;
    seen.add(e.id);
    if(Number.isFinite(e.receiptAt))seen.add('receipt:'+e.id);
  }
  if(j.progressAt==null||seen.size>before)j.progressAt=t.checkedAt;
}
function refreshElapsed(t){
  if(page!=='desk'||t.state!=='running'||!t.result?.startedAt||t.checkedAt<t.result.startedAt)return;
  const seconds=Math.floor((t.checkedAt-t.result.startedAt)/1000);
  for(const node of document.querySelectorAll('[data-elapsed="'+(run.tasks.indexOf(t)+1)+'"]')){
    node.textContent='已用 '+seconds+' 秒';
  }
}
function running(j,v){return v===epoch&&live.get(j.t.id)===j}
function later(j,v,delay){
  clearTimeout(j.timer);
  j.timer=setTimeout(()=>{if(running(j,v))guard(()=>scan(j.t,v))},delay);
}
function rateFeedback(t,r){
  if(!r.rateLimited||t.limitedAt)return;
  const now=Date.now();
  t.limitedAt=now;
  const old=effective();
  rampAllowed=false;
  run.rateCount=(run.rateCount||0)+1;
  run.effectiveLimit=Math.max(1,Math.floor(effective()/2));
  const delay=Math.max(Math.min(60000,5000*2**Math.min(4,run.rateCount-1)),r.retryAfterMs||0);
  run.backoffUntil=Math.max(run.backoffUntil||0,now+delay);
  t.limitAfter=run.effectiveLimit;
  const reason=old+' → '+run.effectiveLimit+' 题，最早 '+when(run.backoffUntil)+' 继续';
  stamp(t,'config','触发限流',reason,now);
  for(const row of run.tasks.filter(eligible)){
    endWait(row,'throttle',now);
    stamp(row,'throttle','限流等待',reason,now);
  }
}
function wakeAfter(delay,v){
  clearTimeout(wake);
  wake=setTimeout(()=>{if(v===epoch&&queue){if(Date.now()>=run.backoffUntil)for(const t of run.tasks.filter(eligible))endWait(t,'throttle');draw();guard(next)}}, Math.min(delay,2147483000));
}
// One dispatcher owns the composer. Only the 100-slot option can look
// ahead on independently verified creation. Grow the waiting window only
// after verified first turns raise the ceiling. After throttling wait for
// every pending first turn before admitting any more work.
const receiptWindow=()=>rampAllowed?Math.min(16,Math.floor(effective()/2)):1;
async function next(){
  if(!queue||active||confirmingStop)return;
  if(pumping){pendingPump=true;return}
  pumping=true;
  const v=epoch;
  try{
    while(v===epoch&&queue&&!active&&!confirmingStop){
      pendingPump=false;
      const awaiting=[...live.values()].filter(j=>!j.ready);
      if(live.size>=effective()||awaiting.some(j=>!j.admitted)||awaiting.length>=receiptWindow()||
         awaiting.some(j=>Date.now()-j.t.sentAt>=120000))return;
      const i=run.tasks.findIndex(t=>!started(t)&&['pending','check'].includes(t.state));
      if(i<0){
        if(live.size)return;
        run.endedAt=Date.now();delete run.pauseReason;
        await release(true);draw();await save();toast('这批任务已结束。');return;
      }
      const t=run.tasks[i];
      if(t.risk){
        if(live.size)return;
        active=t.id;choices=[];t.state='check';select(i,true);
        await release(true);draw();await save();
        return;
      }
      const delay=(run.backoffUntil||0)-Date.now();
      if(delay>0){wakeAfter(delay,v);return}
      for(const row of run.tasks.filter(eligible))endWait(row,'throttle');
      await dispatch(t,v);
    }
  }finally{
    pumping=false;
    if(pendingPump&&queue){pendingPump=false;queueMicrotask(()=>guard(next))}
  }
}
async function dispatch(t,v){
  t.since=Date.now();t.preparedAt=t.since;t.clientVersion=env.version;t.parallelLimit=effective();t.hint='';t.state='sending';
  stamp(t,'prepare','准备发题','并行上限 '+effective()+' 题',t.since);
  const job=reader(t);drawProgress();
  try{await save()}catch(e){
    if(running(job,v)){detach(t);t.state='pending';delete t.since}
    throw e;
  }
  if(!running(job,v))return;
  if(!queue||confirmingStop||live.size>effective()||run.backoffUntil>Date.now()){
    detach(t);t.state='pending';delete t.since;draw();await save();return;
  }
  const {problem,environment,delivery,sentAt,sceneEvents}=await rpc('send',{id:t.id,text:t.question,mode:t.mode||''});
  if(!running(job,v))return;
  t.delivery=delivery;
  if(sceneEvents?.length)eventsFor(t).push(...sceneEvents);
  if(environment?.groupID)t.environment=environment;
  if(delivery==='sent'&&Number.isFinite(sentAt)){
    t.sentAt=sentAt;stamp(t,'sent','提交原题','WorkBuddy 后台发送控件',sentAt);
  }else if(problem)stamp(t,'delivery','发送核对',problem);
  if(delivery==='blocked'&&problem){
    detach(t);t.state='pending';delete t.since;t.hint='本题未发送。'+problem;
    await release(true);select(run.tasks.indexOf(t),true);await save();return;
  }
  if(delivery==='drafted'&&problem){
    t.state='match';t.noResend=true;t.hint=problem;active=t.id;
    await release(true);select(run.tasks.indexOf(t),true);await save();return;
  }
  if(delivery!=='sent'||problem||!environment?.model){
    await uncertain(t,problem||'发送状态不明，请先核对原会话。');return;
  }
  t.state='running';t.noResend=true;t.environment=environment;
  t.hint='正在核对本题的独立会话，请勿重复发送。';
  drawProgress();await save();
  if(running(job,v))await scan(t,v);
}
async function recheck(t){
  if(!t.since||queue||active&&active!==t.id||live.size&&!live.has(t.id))return;
  if(live.get(t.id)?.reading||supplementing)return;
  if(!firstBinding)firstBinding=run.tasks.find(row=>row.result&&row.environment&&!row.bindingIssue&&row.session)?.result||null;
  stamp(t,'check','核对原会话','不重新发送');
  detach(t);active=t.id;choices=[];t.hint='正在核对本次会话…';
  if(!t.session&&t.state!=='match')t.noResend=true;
  t.state=t.session?'running':'match';reader(t,Date.now());draw();
  await scan(t,epoch);
}
async function scan(t,v){
  const j=t&&live.get(t.id);
  if(!j||!running(j,v)||j.reading)return;
  j.reading=true;clearTimeout(j.timer);
  try{
    let candidates;
    try{candidates=await rpc('scan',{taskID:t.id,text:t.question,since:t.since,id:t.session||''})}
    catch(e){if(running(j,v))await uncertain(t,e.message||e);return}
    if(!running(j,v))return;
    candidates=candidates.filter(c=>c.session&&(!t.session||c.session===t.session)&&
      !run.tasks.some(other=>other.id!==t.id&&other.session?.toLowerCase()===c.session.toLowerCase()));
    if(candidates.some(c=>run.tasks.some(other=>other!==t&&other.allocatedSession?.toLowerCase()===c.session.toLowerCase()))){
      await uncertain(t,'首轮记录占用了其他题的新会话。请核对已发题目，不会重发。');return;
    }
    if(t.allocatedSession&&candidates.some(c=>c.session.toLowerCase()!==t.allocatedSession.toLowerCase())){
      await uncertain(t,'首轮记录与新建会话不符。请核对原题，不会重发。');return;
    }
    if(!t.session&&candidates.length>1){
      choices=candidates;active=t.id;t.state='match';t.hint='找到 '+choices.length+' 个同题新会话，选择本次发送的那一个。';
      await release(true);select(run.tasks.indexOf(t),true);await save();return;
    }
    if(candidates.length===1){
      const result=candidates[0];
      const issue=bindingIssue(t,result);
      const changed=!t.session||evidenceKey(t.result)!==evidenceKey(result);
      t.checkedAt=Date.now();
      endWait(t,'receiptWait',t.checkedAt);
      if(!t.confirmedAt){t.confirmedAt=t.checkedAt;stamp(t,'confirmed','核实原会话','已匹配独立会话',t.checkedAt)}
      if(!queue&&changed&&t.result)(t.checks??=[]).push({at:t.checkedAt,note:patchNote(t,result)});
      t.bindingIssue=issue;
      t.session=result.session;t.result=result;t.state=result.state;t.hint=result.error||'';
      if(result.writeSuspected||t.state==='waiting'){
        detach(t);t.state='waiting';t.noResend=true;
        if(!eventsFor(t).some(w=>w.kind==='review'&&!w.end))stamp(t,'review','等待本人核对',result.error||'出现待处理请求');
        t.hint=t.hint||'请到 WorkBuddy 处理补充信息或操作确认后，再核对本题。';
        await release(true);select(run.tasks.indexOf(t),true);await save();return;
      }
      endWait(t,'review');
      if(issue){
        const fields=['applicationID','permissionMode','configuredModel','account'];
        const delta=firstBinding?fields.filter(k=>firstBinding[k]!==result[k]).map(k=>(
          {applicationID:'应用',permissionMode:'会话权限',configuredModel:'模型',account:'账号'}[k]+' '+(firstBinding[k]||'未取得')+' → '+(result[k]||'未取得'))):[];
        stamp(t,'config','环境核对未通过',[issue,...delta].join(' · '));
        await uncertain(t,issue+' 已暂停后续发题。');return;
      }else{
        if(queue&&t.environment&&!firstBinding)firstBinding=result;
        rateFeedback(t,result);
        if(!j.capacityChecked&&['running','done','failed'].includes(result.state)){
          j.capacityChecked=true;
          acknowledgeCapacity(t);
        }
      }
      if(['done','failed'].includes(t.state)){
        if(run.sample)checkTrial(t,result);
        const halt=t.risk||(!result.rateFailure&&t.state==='failed'&&
          /(?:unauthori[sz]ed|forbidden|login|token.expired|未登录|登录失效|授权失效|权限不足|^(?:401|403)$)/i.test([result.errorCode,result.errorDetail].filter(Boolean).join(' ')));
        if(halt)stamp(t,'review','环境异常','需要本人核对权限或账号');
        if(halt&&queue){await release(true);if(!running(j,v))return;select(run.tasks.indexOf(t),true)}
        if(!running(j,v))return;
        // Retain this slot until the final answer is durable.
        drawProgress();await save();
        if(!running(j,v))return;
        detach(t);drawProgress();
        if(queue)await next();
        return;
      }
      if(t.state!=='running'){await uncertain(t,'无法确认本题状态，请核对原会话。');return}
      observeTurn(j,result);
      if(changed||!j.ready){drawProgress();await save()}
      else refreshElapsed(t);
      if(!running(j,v))return;
      if(!j.ready){
        j.ready=true;
        if(queue)guard(next);
      }
    }else if(t.hint==='正在核对本次会话…'){
      t.hint='未找到匹配的记录，请检查是否在新任务中发送了相同的原题。';draw();
    }
    // A sent request can wait inside WorkBuddy for an execution slot.
    // The name of a newly created task is never proof of a matching turn.
    const sent=t.delivery==='sent'&&Number.isFinite(t.sentAt);
    const age=Date.now()-(j.progressAt??(sent?Math.max(t.sentAt,j.from):j.from));
    const timeout=t.session?1800000:sent?600000:90000;
    if(age>timeout){
      await uncertain(t,j.progressAt!=null?'原会话已连续 30 分钟未见新工具调用或回执。请核对原会话，不会重复发题。':
        '等待超时，请检查登录状态和原会话。核对结果不会再次发送。');return
    }
    if(queue && rampAllowed && firstBinding?.account && !t.session && !t.allocatedSession &&
       sent && !candidates.length && age<90000 && (j.retryAt||0)<=Date.now() &&
       !confirmingStop && !run.stoppedAt && !active && pendingCount() && (run.backoffUntil||0)<=Date.now()){
      j.retryAt=Date.now()+1100;
      const proof=await rpc('checkAllocation',{id:t.id,text:t.question});
      if(!running(j,v))return;
      if(proof?.session&&queue){
        const problem=bindingIssue(t,proof);
        const duplicate=run.tasks.some(u=>u!==t&&[u.session,u.allocatedSession].some(s=>s?.toLowerCase()===proof.session.toLowerCase()));
        if(problem||duplicate){await uncertain(t,problem||'多个原题对应同一个新会话，已暂停。');return}
        // Neither t.session nor t.result is set until the exact transcript
        // arrives. This identifier prevents a delayed result from switching rows.
        t.allocatedSession=proof.session;t.allocatedAt=Date.now();
        t.hint='已核对原文及新会话，等待首轮记录。';
        stamp(t,'config','核对新会话','用户消息原文、分组与新会话相符，待首轮记录复核',t.allocatedAt);
        if(!eventsFor(t).some(x=>x.kind==='receiptWait'&&x.end==null))
          stamp(t,'receiptWait','等待核实会话','从提交到取得首条匹配记录，可能与执行时间重叠',t.sentAt);
        drawProgress();await save();
        if(!running(j,v))return;
        j.admitted=true;
        if(queue)guard(next);
      }
    }
    if(!t.session&&sent&&age>=30000&&!j.delayed){
      j.delayed=true;
      t.hint=j.admitted?'已核对原文及新会话，等待 WorkBuddy 写入首轮记录。':'已提交，等待 WorkBuddy 写入首条会话记录。后续题目暂缓发送，请勿重复提交。';
      if(!eventsFor(t).some(x=>x.kind==='receiptWait'&&x.end==null))
        stamp(t,'receiptWait','等待核实会话','从提交到取得首条匹配记录，可能与执行时间重叠',t.sentAt);
      draw();await save();
      if(!running(j,v))return;
    }
    later(j,v,t.session?Math.min(12000,Math.max(1600,live.size*165)):age>=30000?3000:age>=5000?1200:400);
  }finally{j.reading=false}
}
async function uncertain(t,hint){
  detach(t);t.noResend=true;t.hint=hint;t.state='uncertain';
  await release(true);select(run.tasks.indexOf(t),true);await save();
}
async function stop(){
  confirmingStop=false;closeModal();clearReaders();
  run.stoppedAt=Date.now();delete run.pauseReason;
  for(const t of run.tasks){
    if(finished(t))continue;
    for(const kind of ['throttle','pause','review'])endWait(t,kind,run.stoppedAt);
    stamp(t,'stop','停止评测','本人确认停止',run.stoppedAt);
    if(!started(t)){t.state='stopped';t.hint='已停止，未发出此题。'}
    else if(started(t)&&!finished(t)){
      t.noResend=true;t.state='uncertain';t.hint='已停止后续发题。请核对原会话，已发出的任务可能仍在运行。';
    }
  }
  page='desk';draw();await rpc('cancel');await save();
}

function matchError(t,result){
  if(!result?.session||result.session!==t.session||result.writeSuspected)return '原会话或只读状态未能核实';
  if(!['done','failed'].includes(result.state))return '未取得新的完整首轮记录';
  return bindingIssue(t,result);
}
// Dictionary order can change across SQLite polls and the WebKit bridge.
function evidenceKey(obj){
  return JSON.stringify(obj,(_,x)=>x&&typeof x==='object'&&!Array.isArray(x)?
    Object.fromEntries(Object.keys(x).sort().map(k=>[k,x[k]])):x);
}
function patchNote(t,result){
  const before=t.result||{},old=before.events||[],updated=result.events||[];
  const index=new Map(old.map(e=>[e.id,e]));
  const changes=[];
  if(before.state!==result.state)changes.push('更新题目状态');
  if(!before.answer&&result.answer)changes.push('补回可见回答');
  if(updated.length>old.length)changes.push('补回 '+(updated.length-old.length)+' 条记录');
  for(const ev of updated){
    const was=index.get(ev.id);
    if(was?.api&&ev.api?.dataCode&&ev.api.dataCode!=='0'&&was.api.dataCode!==ev.api.dataCode){
      const item='补回数据状态 '+ev.api.dataCode;
      if(!changes.includes(item))changes.push(item);
    }
    if(was?.api&&ev.api&&was.api.status!==ev.api.status){
      const words={success:'成功',failed:'失败',unknown:'未知'};
      changes.push((ev.api.path||'接口')+' '+words[was.api.status]+' → '+words[ev.api.status]);
    }
  }
  return changes.join('、')||(evidenceKey(before)===evidenceKey(result)?'未发现新记录':'更新原会话证据');
}
async function supplement(tasks){
  if(busy()||loading)return;
  supplementing=true;draw();
  let changed=0,missed=0;
  firstBinding=run.tasks.find(t=>t.environment&&t.result&&t.session&&!t.bindingIssue)?.result||null;
  try{
    for(const t of tasks){
      if(!t.session||!t.since)continue;
      let note,results;
      try{results=await rpc('scan',{taskID:t.id,text:t.question,since:t.since,id:t.session})}
      catch(err){note=String(err?.message||err)}
      const r=results?.length===1?results[0]:null;
      const reason=note||matchError(t,r);
      if(reason){note=reason+'，已保留上次记录';missed++}
      else{
        const fresh=r.events||[],previous=t.result?.events||[];
        const partial=previous.some(e=>!fresh.some(a=>a.id===e.id&&(
          !e.api||a.api&&(e.api.status==='unknown'||a.api.conflict||a.api.status===e.api.status&&a.api.code===e.api.code))))||
          (t.result?.answer&&!r.answer);
        if(partial){note='原记录不全或回执冲突，已保留上次记录';missed++}
        else{
          note=patchNote(t,r);
          if(note!=='未发现新记录')changed++;
          t.result=r;t.hint=r.error||'';t.state=r.state;
          if(run.sample)checkTrial(t,r);
        }
      }
      t.checkedAt=Date.now();(t.checks??=[]).push({at:t.checkedAt,note});
    }
    await save();
  }finally{supplementing=false;draw()}
  toast(`已更新 ${changed} 题 · ${missed} 题未能核实 · 未重新发题`);
}
function checkTrial(t,r){
  if(t.state!=='done')return;
  if(!/^[\s「“"‘]*连接成功[」”"’。！!\s.]*$/.test(r.answer||'')){
    t.state='failed';t.hint='未收到预期的「连接成功」回执，请核对登录和模型后重试。';return;
  }
  sampleReceipt=run.id;
}
async function loadBatch(id){
  if(busy()||loading)return;
  closeModal();await saving;
  openRun(await rpc('load',{id}));
  if(page==='setup')await readEnvironment();
}
const actions={
  close:closeModal,refresh:readEnvironment,open:()=>rpc('open'),settings:()=>rpc('settings'),install:()=>rpc('install'),locate:()=>rpc('locate'),
  sample:()=>accept(true),import:pick,template:()=>output('template'),
  resetAX:()=>dialog('重置 BuddyBench 的辅助功能授权？','<p>系统会移除本应用的辅助功能授权。之后请重新添加当前副本并开启开关。题集与报告不受影响。</p>',B('confirmReset','确认重置','btn danger')),
  confirmReset:async()=>{
    if(busy()||env.onDiskImage)return;
    closeModal();
    try{await rpc('resetAccess',{confirmed:true})}
    catch(e){toast('未能重置授权，请核对当前副本。'+(e.message||e));return}
    resetNotice='请在辅助功能中添加当前 BuddyBench 并开启开关，再返回重新检查。';
    await readEnvironment();
  },
  desk:()=>{page='desk';draw()},setup:async()=>{if(!busy()){page='setup';await readEnvironment()}},
  review:()=>dialog('核对原题 · '+run.tasks.length+' 行',reviewRows(),B('import','更换文件','btn primary')),
  start:()=>start(),launch,
  current:()=>select(run.tasks.indexOf(focusJob())),
  attention:()=>select(run.tasks.findIndex(t=>['uncertain','waiting','match'].includes(t.state))),
  pause:async()=>{pauseTasks('本人暂停发题');await release();draw();await save();toast('已暂停补题，继续收集已发题目。')},
  stop:()=>{confirmingStop=true;dialog('停止这批评测？','<p>确认后停止发题和收集，保存当前记录。已提交的任务可能仍在 WorkBuddy 执行。</p>',B('end','确认停止','btn danger'))},
  end:stop,
  skip:async()=>{
    const t=run.tasks[selected];
    if(started(t)||t.issue||live.size||queue||active&&active!==t.id||run.startedAt&&!t.risk)return;
    t.state='skip';t.hint=t.risk||'本人跳过';active=null;draw();await save();
  },
  supplement:()=>supplement([run.tasks[selected]]),
  supplementAll:()=>supplement(run.tasks.filter(t=>finished(t)||t.state==='uncertain')),
  recheck:()=>recheck(run.tasks[selected]),
  choose:async i=>{
    const t=focusJob(),c=choices[i];if(!t||!c||t.session)return;
    t.session=c.session;choices=[];await save();await recheck(t);
  },
  copyA:async()=>{if(await rpc('copy',{text:run.tasks[selected].result.answer}))toast('已复制回答原文')},
  export:()=>exportDialog(),download:()=>output($('#fileType').value),
  history:async()=>{
    if(busy()||loading)return;
    runs=await rpc('list');
    dialog('本机记录',`<div class=limited>${runs.map((r,i)=>B('load',`<span class="cuts">${esc(r.name)}</span>
      <small>${esc([r.state,r.count?r.count+' 题':'',when(r.startedAt||r.time)].filter(Boolean).join(' · '))}</small>`,'picker','data-index="'+i+'"')).join('')||'<p class=soft>尚未保存题集</p>'}</div>`);
  },
  load:i=>loadBatch(runs[i].id),
  returnBatch:()=>loadBatch(run.returnID)
};
document.addEventListener('click',e=>{
  const b=e.target.closest('[data-do]');
  if(!b||b.disabled||overlay.childNodes.length&&!overlay.contains(b))return;
  guard(()=>actions[b.dataset.do]?.(Number(b.dataset.index)));
});
document.addEventListener('keydown',e=>{if(e.key==='Escape')closeModal()});
document.addEventListener('change',e=>{
  if(e.target.id==='agree')updateReady();
  if(['fileType','fileScope','shareText','shareEvidence'].includes(e.target.id))exportPreview();
});
guard(async()=>{
  env=await rpc('env');
  runs=await rpc('list');
  if(runs.length)openRun(await rpc('load',{id:runs[0].id}));
  if(page==='setup')await readEnvironment();else draw();
});
