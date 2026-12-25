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
const sec=n=>Number.isFinite(n)&&n>=0?(n>0&&n<100?'<0.1':(n/1000).toFixed(1))+' 秒':'未取得';
const when=n=>n?new Date(n).toLocaleString('zh-CN',{hour12:false}):'时间未知';
let env={}, run=null, page='setup', selected=0, tab=0, search='', filter='', runs=[], preview=null, view='detail';
let firstBinding=null, previewTarget={}, checkingTarget=false;
let connectedThisLaunch=false, sampleReceipt='', active=null, queue=false, manual=false, epoch=0, loading=false, choices=[], msgTimer, noteTimer, saving=Promise.resolve();
const VERSION='0.5.0';
const stateText={invalid:'需修正',pending:'排队中',check:'待核对',sending:'发送中',running:'运行中',match:'待关联',waiting:'待处理',done:'已完成',failed:'失败',skip:'已跳过',stopped:'已停止',uncertain:'待复查'};
const verdictText={'':'未评',pass:'通过',partial:'部分通过',fail:'未通过'};
// A metric is a view over data already captured from WorkBuddy. Selecting one
// never changes dispatch, permissions or the underlying transcript scan.
const METRICS=[
  {id:'totalMs',label:'整题用时',short:'整题',kind:'duration',group:'耗时',desc:'原题发出至本轮结束的整段时间'},
  {id:'firstMs',label:'首次回复',short:'首答',kind:'duration',group:'耗时',desc:'原题发出至首条可见回复'},
  {id:'modelMs',label:'模型耗时',short:'模型',kind:'duration',group:'耗时',desc:'模型请求区间按时间并集合计'},
  {id:'toolMs',label:'工具耗时',short:'工具',kind:'duration',group:'耗时',desc:'工具调用区间按时间并集合计'},
  {id:'waitMs',label:'等待本人',short:'等待',kind:'duration',group:'耗时',desc:'等待用户补充信息或确认的区间'},
  {id:'modelCalls',label:'模型请求',short:'模型请求',kind:'count',group:'调用',desc:'本题记录的模型请求次数'},
  {id:'toolCalls',label:'工具调用',short:'工具调用',kind:'count',group:'调用',desc:'本题记录的工具调用次数'},
  {id:'failedCalls',label:'失败调用',short:'失败调用',kind:'count',group:'调用',desc:'状态为失败的调用次数，含业务失败'},
  {id:'skills',label:'已加载技能',short:'技能',kind:'list',group:'能力',desc:'记录可核实的已加载技能'},
  {id:'connectors',label:'已调用连接器',short:'连接器',kind:'list',group:'能力',desc:'记录可核实的已调用连接器'},
  {id:'model',label:'实际模型',short:'模型',kind:'text',group:'配置',desc:'实际请求或回复中记录的模型'},
  {id:'mode',label:'应用与模式',short:'模式',kind:'text',group:'配置',desc:'实际会话的应用和工作模式'},
  {id:'permission',label:'会话权限',short:'权限',kind:'text',group:'配置',desc:'WorkBuddy 会话的权限模式，不代表店铺授权'},
  {id:'rateLimited',label:'遇到限流',short:'限流',kind:'flag',group:'异常',desc:'是否收到明确的请求限流信号'},
  {id:'writeRisk',label:'疑似写入',short:'写入风险',kind:'flag',group:'异常',desc:'是否识别到疑似写入调用，需人工核实'},
  {id:'verdict',label:'人工判定',short:'判定',kind:'verdict',group:'质量',desc:'对照参考答案和要求给出的人工结论'},
  {id:'note',label:'评测备注',short:'备注',kind:'note',group:'质量',desc:'记录差异、业务口径问题或后续动作'}
];
const METRIC_BY_ID=Object.fromEntries(METRICS.map(m=>[m.id,m]));
const METRIC_GROUPS=[...new Set(METRICS.map(m=>m.group))];
const PRESETS=[
  {id:'standard',label:'标准',ids:['totalMs','firstMs','modelCalls','toolCalls','failedCalls','verdict','note']},
  {id:'speed',label:'效率',ids:['totalMs','firstMs','modelMs','toolMs','modelCalls','toolCalls','failedCalls']},
  {id:'calls',label:'调用与能力',ids:['modelCalls','toolCalls','failedCalls','skills','connectors','model','permission']},
  {id:'all',label:'全部',ids:METRICS.map(m=>m.id)}
];
const defaultMetrics=()=>[...PRESETS[0].ids];
function normMetrics(value){
  const set=new Set(Array.isArray(value)?value:defaultMetrics());
  const picked=METRICS.filter(m=>set.has(m.id)).map(m=>m.id);
  return picked.length?picked:defaultMetrics();
}
const sameSet=(a,b)=>a.length===b.length&&a.every(x=>b.includes(x));
const presetOf=ids=>PRESETS.find(p=>sameSet(p.ids,ids));
const metricSummary=ids=>{const list=normMetrics(ids),p=presetOf(list);return (p?p.label:'自定义')+' · '+list.length+' 项'};
const permText=v=>({fullAccess:'完全访问',default:'默认',plan:'计划模式'})[v]||v||'';
const metricHas=id=>!!run&&normMetrics(run.metrics).includes(id);
const finished=t=>['done','failed','skip','stopped','invalid'].includes(t.state);
const started=t=>!!t.since;
// The native window is a single writer. Each verified session has its own
// reader, timer and lifetime. Only rows awaiting attention use "active".
const live=new Map(), caps=[1,2,4,8];
let pumping=false, wake, pendingPump=false;
const cap=n=>caps.includes(n)?n:8;
const busy=()=>queue||!!active||live.size>0;
const focusJob=()=>run?.tasks.find(t=>t.id===active)||[...live.values()].find(j=>!j.t.session)?.t||live.values().next().value?.t;
const batchName=()=> '评测-'+run.id.replace(/-/g,'').slice(0,10).toUpperCase();
const pendingCount=()=>run.tasks.filter(t=>!started(t)&&t.state==='pending').length;
const effective=()=>Math.min(cap(run.limit),cap(run.effectiveLimit));
function clearReaders(){
  for(const j of live.values())clearTimeout(j.timer);
  live.clear();clearTimeout(wake);pendingPump=false;epoch++;
  active=null;choices=[];queue=false;
}
function detach(t){
  clearTimeout(live.get(t.id)?.timer);live.delete(t.id);
  if(active===t.id){active=null;choices=[]}
}
const tag=t=>t.state==='done'?['green','ok']:['failed','invalid'].includes(t.state)?['red','warn']:['running','sending'].includes(t.state)?['blue','wait']:['pending','skip','stopped'].includes(t.state)?['soft','pending']:['warn','warn'];
const status=t=>`<span class="state ${tag(t)[0]}">${I(tag(t)[1])}${stateText[t.state]}</span>`;
function metricValue(t,id){
  const r=t.result||{}, events=Array.isArray(r.events)?r.events:null, has=!!t.result;
  switch(id){
    case 'totalMs': case 'firstMs': case 'modelMs': case 'toolMs': case 'waitMs':
      return Number.isFinite(r[id])?r[id]:null;
    case 'modelCalls': return events?events.filter(e=>e.kind==='model').length:null;
    case 'toolCalls': return events?events.filter(e=>e.kind==='tool').length:null;
    case 'failedCalls': return events?events.filter(e=>e.kind==='tool'&&['failed','error'].includes(e.status)).length:null;
    case 'skills': return has?(Array.isArray(r.skills)?r.skills:[]):null;
    case 'connectors': return has?(Array.isArray(r.connectors)?r.connectors:[]):null;
    case 'model': return has?(r.model||''):null;
    case 'mode': return has?(r.mode||''):null;
    case 'permission': return has?permText(r.permissionMode):null;
    case 'rateLimited': return has?!!(r.rateLimited||t.limitAfter):null;
    case 'writeRisk': return has?!!(r.writeSuspected||(events||[]).some(e=>e.writeSuspected)):null;
    case 'verdict': return t.verdict||'';
    case 'note': return t.note||'';
  }
  return null;
}
function metricText(t,id){
  const m=METRIC_BY_ID[id], v=metricValue(t,id);
  if(v===null||v===undefined)return '未取得';
  if(m.kind==='duration')return sec(v);
  if(m.kind==='count')return String(v);
  if(m.kind==='list')return v.length?v.join('、'):'无';
  if(m.kind==='flag')return v?(id==='writeRisk'?'疑似':'是'):(id==='writeRisk'?'未发现':'否');
  if(m.kind==='verdict')return verdictText[v]||'未评';
  if(m.kind==='note')return v||'—';
  return v||'未取得';
}
function metricCell(t,id){
  const m=METRIC_BY_ID[id], v=metricValue(t,id);
  if(id==='verdict')return `<span class="vbadge v-${v||'none'}">${esc(verdictText[v]||'未评')}</span>`;
  if(id==='writeRisk')return v===null?'<span class="faint">未取得</span>':v?'<span class="flag bad">疑似写入</span>':'<span class="flag ok">未发现</span>';
  if(id==='rateLimited')return v===null?'<span class="faint">未取得</span>':v?'<span class="flag warn">是</span>':'<span class="faint">否</span>';
  if(m.kind==='list')return v===null?'<span class="faint">未取得</span>':(v.length?esc(v.join('、')):'<span class="faint">无</span>');
  if(id==='note')return v?`<span title="${esc(v)}">${esc(v.length>30?v.slice(0,30)+'…':v)}</span>`:'<span class="faint">—</span>';
  if(['duration','count','text','flag'].includes(m.kind)){
    if(v===null||v==='')return '<span class="faint">未取得</span>';
    return m.kind==='duration'?esc(sec(v)):esc(String(v));
  }
  return esc(metricText(t,id));
}
function metricGrid(selected){
  const picked=new Set(normMetrics(selected));
  return METRIC_GROUPS.map(group=>`<div class=metricGroup><small>${esc(group)}</small><div class=metricChips>${METRICS.filter(m=>m.group===group).map(m=>
    `<label class=metricChip title="${esc(m.desc)}"><input type=checkbox name=metric value="${m.id}" ${picked.has(m.id)?'checked':''}><span>${esc(m.label)}</span></label>`).join('')}</div></div>`).join('');
}
function metricPresetBar(selected){
  const p=presetOf(normMetrics(selected));
  return `<div class=metricPresets role=group aria-label="指标预设">${PRESETS.map((item,i)=>B('metricPreset',esc(item.label),'preset'+(p&&p.id===item.id?' active':''),'data-index="'+i+'"')).join('')}</div>`;
}
function metricPanel(selected){
  return `${metricPresetBar(selected)}<div class=metricGroups>${metricGrid(selected)}</div>`;
}
function syncMetricPanel(panel,ids){
  const picked=normMetrics(ids), p=presetOf(picked);
  panel.querySelectorAll('.metricSummary').forEach(el=>{el.textContent=metricSummary(picked)});
  panel.querySelectorAll('.preset').forEach((el,i)=>el.classList.toggle('active',!!p&&PRESETS[i].id===p.id));
}
function summaryData(ids){
  const cards=[], valid=run.tasks.filter(t=>t.state!=='invalid'), done=valid.filter(t=>t.state==='done');
  const notes=[];
  if(done.length)notes.push('已完成 '+done.length+' 题');
  if(valid.some(t=>t.state==='failed'))notes.push('失败 '+valid.filter(t=>t.state==='failed').length);
  if(valid.some(t=>['waiting','uncertain','match'].includes(t.state)))notes.push('待处理 '+valid.filter(t=>['waiting','uncertain','match'].includes(t.state)).length);
  if(valid.some(t=>t.state==='pending'||t.state==='sending'||t.state==='running'))notes.push('未完成 '+valid.filter(t=>['pending','sending','running','check'].includes(t.state)).length);
  if(valid.some(t=>t.state==='skip'||t.state==='stopped'))notes.push('未运行 '+valid.filter(t=>t.state==='skip'||t.state==='stopped').length);
  cards.push({label:'完成进度',value:done.length+' / '+valid.length,note:notes.join(' · ')||'尚无题目'});
  const pick=list=>list.map(v=>v).filter(Number.isFinite);
  const avg=list=>list.reduce((a,b)=>a+b,0)/(list.length||1);
  if(ids.includes('totalMs')){
    const v=pick(valid.map(t=>metricValue(t,'totalMs')));
    cards.push(v.length?{label:'整题用时',value:'平均 '+sec(avg(v)),note:'最长 '+sec(Math.max(...v))+' · 共 '+v.length+' 题'}:{label:'整题用时',value:'未取得',note:'尚无完成的整题记录'});
  }
  if(ids.includes('firstMs')){
    const v=pick(valid.map(t=>metricValue(t,'firstMs')));
    cards.push(v.length?{label:'首次回复',value:'平均 '+sec(avg(v)),note:'最长 '+sec(Math.max(...v))+' · 共 '+v.length+' 题'}:{label:'首次回复',value:'未取得',note:'尚无首次回复记录'});
  }
  const parts=['modelMs','toolMs','waitMs'].filter(id=>ids.includes(id)).map(id=>{
    const v=pick(valid.map(t=>metricValue(t,id)));
    return v.length?METRIC_BY_ID[id].short+' '+sec(avg(v)):METRIC_BY_ID[id].short+' 未取得';
  });
  if(parts.length)cards.push({label:'分项耗时',value:parts[0],note:parts.slice(1).join(' · ')});
  const callIds=['modelCalls','toolCalls','failedCalls'].filter(id=>ids.includes(id));
  if(callIds.length){
    const sums=callIds.map(id=>({id,n:pick(valid.map(t=>metricValue(t,id))).reduce((a,b)=>a+b,0),known:pick(valid.map(t=>metricValue(t,id))).length}));
    const known=sums.some(s=>s.known>0), hasTool=callIds.includes('toolCalls'), hasFail=callIds.includes('failedCalls'), hasModel=callIds.includes('modelCalls');
    const total=sums.filter(s=>s.id!=='failedCalls'||!hasTool).reduce((a,s)=>a+s.n,0);
    const label=hasModel&&hasTool?'模型与工具调用':hasFail&&!hasModel&&!hasTool?'失败调用':'调用统计';
    const shortName={modelCalls:'模型',toolCalls:'工具',failedCalls:'失败'};
    const note=sums.map(s=>shortName[s.id]+' '+s.n+(s.id==='failedCalls'&&hasTool?' 含于工具':'')).join(' · ');
    cards.push(known?{label,value:'合计 '+total+' 次',note}:{label,value:'未取得',note:'尚无调用记录'});
  }
  const abilityIds=['skills','connectors'].filter(id=>ids.includes(id));
  if(abilityIds.length){
    const all=abilityIds.map(id=>({id,set:new Set(valid.flatMap(t=>metricValue(t,id)||[])),known:valid.some(t=>metricValue(t,id)!==null)}));
    cards.push(all.some(a=>a.known)?{label:'能力覆盖',value:new Set(all.flatMap(a=>[...a.set])).size+' 类',note:all.map(a=>METRIC_BY_ID[a.id].short+' '+a.set.size+' 项').join(' · ')}:{label:'能力覆盖',value:'未取得',note:'尚无能力调用记录'});
  }
  if(ids.includes('verdict')){
    const rated=valid.filter(t=>t.verdict), count=k=>rated.filter(t=>t.verdict===k).length;
    cards.push(rated.length?{label:'人工判定',value:'已评 '+rated.length+' / '+valid.length,note:'通过 '+count('pass')+' · 部分通过 '+count('partial')+' · 未通过 '+count('fail')}:{label:'人工判定',value:'未评',note:'共 '+valid.length+' 题，可在逐题详情填写'});
  }
  if(ids.includes('rateLimited')){
    const n=valid.filter(t=>metricValue(t,'rateLimited')===true).length;
    cards.push({label:'遇到限流',value:n+' 题',note:'初始上限 '+cap(run.limit)+' · 当前上限 '+effective()+' 题'+(run.rateCount?' · 触发 '+run.rateCount+' 次':'')});
  }
  if(ids.includes('writeRisk')){
    const known=valid.filter(t=>metricValue(t,'writeRisk')!==null), n=known.filter(t=>metricValue(t,'writeRisk')===true).length;
    cards.push(known.length?{label:'疑似写入',value:n+' 题',note:n?'需人工核实店铺实际变化':'未发现疑似写入调用'}:{label:'疑似写入',value:'未取得',note:'尚无调用记录'});
  }
  return cards;
}
function summaryHTML(ids){
  return summaryData(ids).map(c=>`<div class=sumCard><small>${esc(c.label)}</small><b>${esc(c.value)}</b>${c.note?`<span>${esc(c.note)}</span>`:''}</div>`).join('');
}
function metricTiles(t){
  const skip=['totalMs','firstMs','modelMs','toolMs','waitMs','verdict','note'];
  const ids=normMetrics(run.metrics).filter(id=>!skip.includes(id));
  if(!ids.length)return '';
  return `<div class=metricTiles>${ids.map(id=>`<div class=metricTile><small>${esc(METRIC_BY_ID[id].label)}</small><div class=tileVal>${metricCell(t,id)}</div></div>`).join('')}</div>`;
}
function viewBar(active){
  const n=normMetrics(run.metrics).length;
  return `<div class=viewBar><div class=viewSwitch role=tablist aria-label="结果视图">
    <button type=button role=tab aria-selected="${active==='overview'}" class="${active==='overview'?'active':''}" data-do="view" data-index="0">结果总览</button>
    <button type=button role=tab aria-selected="${active==='detail'}" class="${active==='detail'?'active':''}" data-do="view" data-index="1">逐题详情</button>
  </div><span class=grow></span>${B('metrics','调整指标 · '+n+' 项','link mini')}</div>`;
}
function overview(){
  const ids=normMetrics(run.metrics);
  const head=ids.map(id=>{const m=METRIC_BY_ID[id];return `<th title="${esc(m.label+'：'+m.desc)}">${esc(m.short)}</th>`}).join('');
  const rows=run.tasks.map((t,i)=>{
    const cells=ids.map(id=>{
      let cls='mono';
      if(['verdict','note','skills','connectors','mode','model'].includes(id))cls+=' wrap';
      const v=metricValue(t,id);
      if(id==='failedCalls'&&v>0)cls+=' bad';
      if(id==='writeRisk'&&v)cls+=' bad';
      if(id==='rateLimited'&&v)cls+=' warn';
      return `<td class="${cls}">${metricCell(t,id)}</td>`;
    }).join('');
    return `<tr data-do="pick" data-index="${i}" title="查看本题详情">
      <td class=ovIndex>${String(i+1).padStart(2,'0')}</td>
      <td class=ovTask><b>${esc(t.title||t.row||'第 '+(i+1)+' 题')}</b><small>${esc(t.question||t.issue||'')}</small></td>
      <td>${status(t)}</td>${cells}<td class=ovGo title="查看本题详情">→</td></tr>`;
  }).join('')||`<tr><td colspan="${ids.length+4}" class="soft">暂无可显示的题目</td></tr>`;
  const meta=[run.startedAt?'开始 '+when(run.startedAt):'',run.endedAt?'结束 '+when(run.endedAt):''].filter(Boolean).join(' · ');
  return `<article class=overview>${viewBar('overview')}
    <div class=ovHead><div><h2>结果总览</h2><p class=sub>${esc(run.name)} · 按原题顺序 · ${ids.length} 项指标</p></div><small>${esc(meta)}</small></div>
    <div class=summaryGrid>${summaryHTML(ids)}</div>
    <div class=ovTableWrap><table class=overviewTable><thead><tr><th>#</th><th>题目</th><th>状态</th>${head}<th></th></tr></thead><tbody>${rows}</tbody></table></div>
    <p class="mini soft" style="margin-top:12px">点击任一行查看原题、回答和调用链。汇总仅统计有效题目，未取得的数据不计入平均值。</p>
  </article>`;
}
function reviewBox(t){
  const showV=metricHas('verdict'), showN=metricHas('note');
  if(!showV&&!showN)return '';
  return `<div class=reviewBox>${showV?`<div class="row reviewLine"><b>人工判定</b><div class="seg verdictSeg" role=radiogroup aria-label="人工判定">${Object.entries(verdictText).map(([key,label])=>
    `<label><input type=radio name=verdict value="${key}" ${((t.verdict||'')===key)?'checked':''}><span>${label}</span></label>`).join('')}</div></div>`:''}
    ${showN?`<textarea id=note rows=2 placeholder="记录回答与参考答案的差异、业务口径问题或后续动作…">${esc(t.note||'')}</textarea>`:''}
    <small class=mini>人工判定和备注只保存在本机，不改变自动评测结果。</small></div>`;
}
function csvHeader(m){
  const unit={duration:'（秒）',count:'（次）'}[m.kind]||'';
  return m.label+unit;
}
function csvMetric(t,id){
  const m=METRIC_BY_ID[id], v=metricValue(t,id);
  if(m.kind==='duration')return v===null?'':(v/1000).toFixed(3);
  if(m.kind==='flag')return v===null?'':(v?'是':'否');
  if(m.kind==='verdict')return verdictText[v||'']||'未评';
  if(m.kind==='note')return t.note||'';
  if(m.kind==='list')return v===null?'':v.join('、');
  if(m.kind==='count')return v===null?'':v;
  return v===null?'':v;
}
function toast(msg){clearTimeout(msgTimer);$('#toast').textContent=msg;msgTimer=setTimeout(()=>$('#toast').textContent='',4500)}
function closeModal(){checkingTarget=false;overlay.innerHTML=''}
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
function save(){
  if(!run)return Promise.resolve();
  const copy=JSON.parse(JSON.stringify(run));
  saving=saving.catch(()=>{}).then(()=>rpc('save',{run:copy}));
  return saving;
}
async function readEnvironment() {
  env=await rpc('env');
  if(!env.running){connectedThisLaunch=false;sampleReceipt=''}
  if($('#agree'))updateReady();
  if(!root.childNodes.length||page==='setup'||!run)draw();
  else if($('#conn'))$('#conn').innerHTML=conn();
}
window.refreshEnv=()=>guard(readEnvironment);
function conn(){
  if((queue||live.size)&&!manual)return '<i class="dot blue"></i>评测占用 WorkBuddy';
  const verified=connectedThisLaunch;
  return `<i class="dot ${env.running?'green':'soft'}"></i>${!env.installed?'安装 WorkBuddy':!env.running?'打开 WorkBuddy':verified?'WorkBuddy 已连接':'WorkBuddy 已打开'}`;
}
function header(){
  return `<header>${mark}<div class=name>BuddyBench</div><div class=line></div><b>本地评测</b><span class=grow></span>${
    page==='setup'? (run?link('desk','返回工作台'):''):
    B('setup',conn(),'state','id="conn"')+'<div class=line></div>'+B('template','下载样表','link mini')+
    (run?B('export',I('export')+'导出结果'):'')+B('import',I('add')+(loading?'读取中…':'导入题集'),'btn primary',busy()||loading?'disabled':'')
  }</header>`;
}
function setup(){
  const ok=`<span class="state green">${I('ok',17)}已就绪</span>`;
  const row=(icon,a,b,meta)=>`<section class=check><div class=badge>${I(icon,23)}</div><div class=grow><h3>${a}</h3><small>${b}</small></div>${meta}</section>`;
  const sampleDone=run?.sample&&run.id===sampleReceipt&&run.tasks[0].state==='done';
  return `<div class=setup><div class=start><div class=mark>${I('logo',42)}</div><h1>连接你的 WorkBuddy</h1><p class=soft style="margin-top:9px">在这台 Mac 上运行评测，题集和报告由你保管。</p><div class=group>${
    row('laptop','WorkBuddy 客户端',env.running?'已打开 · 版本 '+esc(env.version||'未知')+' · 请确认已登录':env.installed?'请打开 WorkBuddy 并登录自己的账号。':'请先安装 WorkBuddy，再登录自己的账号。',env.running?ok:B(env.installed?'open':'install',env.installed?'打开登录':'官方下载 '+I('arrow',15)))+
    row('shield','辅助功能权限',env.ax?'在 WorkBuddy 逐题新建普通会话并发送原题。':'允许自动发题，或选择手动发送。',env.ax?ok:B('settings','前往设置 '+I('arrow',15)))+
    row('message','试跑一道题',sampleDone?'已收到本次示例回答。':'用当前账号发送一句问候，会消耗模型额度。',sampleDone?link('desk','查看回答'):B('sample',env.ax?'试跑示例':'手动试跑','btn',!env.running||busy()||loading?'disabled':''))
  }</div><section style="justify-content:space-between">${run?link('desk','查看评测记录'):B('import',loading?'读取中…':'先导入题集','link',loading?'disabled':'')}${link('template','下载样表') }${B('refresh','重新检查','btn primary big')}</section></div></div>`;
}
function tasks(){
  const q=search.trim().toLowerCase();
  return run.tasks.map((t,i)=>{
    if((q&&!(t.title+'\n'+t.question).toLowerCase().includes(q))||(filter&&t.state!==filter))return '';
    const [tone,icon]=tag(t);
    return B('select',`<span class="${tone}">${I(icon,17)}</span><span>${esc(t.title||t.question||t.row)}</span><small>${t.state==='done'&&Number.isFinite(t.result.totalMs)?sec(t.result.totalMs):stateText[t.state]}</small>`,'row item '+(i===selected?'selected ':'')+(live.has(t.id)?'running':''),`data-index="${i}" title="${esc(t.title||t.question)}"`);
  }).join('')||'<p class="soft peek">没有匹配的题目</p>';
}
function left(){
  const valid=run.tasks.filter(t=>t.state!=='invalid'), done=valid.filter(t=>t.state==='done').length;
  const failed=valid.filter(t=>t.state==='failed').length;
  const pending=valid.some(t=>!finished(t));
  const working=valid.filter(t=>t.state==='sending'||t.state==='running').length;
  const waiting=valid.filter(t=>['uncertain','waiting','match','check'].includes(t.state)).length;
  const counts=[working+' 题运行中',pendingCount()+' 题排队中','上限 '+effective()+' 题'];
  const reduced=run.rateCount>0, cooling=queue&&run.backoffUntil>Date.now();
  const note=cooling?'已限流，'+new Date(run.backoffUntil).toLocaleTimeString('zh-CN',{hour12:false})+' 后继续':
    !queue&&working?'已暂停补题，继续收集回答':waiting?waiting+' 题需核对':reduced?'限流后上限调整为 '+effective()+' 题':'';
  const act=queue?B('pause',I('pause')+'暂停队列','link'):busy()?link('current','查看当前题'):pending?B('start',I('play')+(valid.some(started)?'继续评测':'开始评测'),'btn primary'):link('history','历史记录');
  return `<aside><div class=leftHead>${B('history','<span class="grow cut">'+esc(run.name)+'</span>'+I('down',15),'chooser',busy()?'disabled':'')}
    <div class="row task-line"><span class=grow>已完成 ${done} / ${valid.length}</span>${act}${busy()?B('stop','停止','red'):''}</div>
    <div class="counters" role=status>${counts.join('　·　')}</div>
    ${note||failed?'<div class="queueNote">'+[note,failed?failed+' 题失败':''].filter(Boolean).join(' · ')+'</div>':''}
    <div class=track><i style="width:${done/(valid.length||1)*100}%"></i></div>
    <div class="row field">${I('search')}<input class=grow type=search id=search aria-label="搜索任务" placeholder="搜索任务" value="${esc(search)}"><select id=filter aria-label="筛选状态"><option value="">全部</option>${Object.keys(stateText).filter(k=>run.tasks.some(t=>t.state===k)||k===filter).map(k=>`<option value="${k}" ${k===filter?'selected':''}>${stateText[k]}</option>`).join('')}</select></div></div>
    <div class=tasks>${tasks()}</div></aside>`;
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
function chart(r){
  const ids=normMetrics(run.metrics), ev=r.events||[], picked=id=>ids.includes(id);
  const blocks=[['模型',r.modelMs,'#6166e5','modelMs'],['工具',r.toolMs,'#2fa99e','toolMs'],['等待本人',r.waitMs,'#e6a14a','waitMs']].filter(([k,v,,id])=>picked(id)&&Number.isFinite(v));
  const showTotal=picked('totalMs'), showFirst=picked('firstMs');
  if(!showTotal&&!showFirst&&!blocks.length)return '';
  const max=Math.max(showTotal?r.totalMs||0:0,...blocks.map(b=>b[1]||0),1);
  const head=showTotal?`<h3>整题耗时</h3><b>${sec(r.totalMs)}</b>${showFirst?'<span class=grow></span><small>首次回复 '+sec(r.firstMs)+'</small>':''}`:
    showFirst?`<h3>首次回复</h3><b>${sec(r.firstMs)}</b>`:'<h3>耗时分解</h3>';
  const counts=[picked('modelCalls')?ev.filter(e=>e.kind==='model').length+' 次模型请求':'',picked('toolCalls')?ev.filter(e=>e.kind==='tool').length+' 次工具调用':''].filter(Boolean);
  return `<div class=chart><div class="row monos">${head}</div>
    ${blocks.length?`<div class="legend foot">${blocks.map(([name,v,color])=>`<small><i class=dot style="color:${color}"></i>${name} <b>${sec(v)}</b></small>`).join('')}</div>
    ${blocks.map(([name,v,color])=>`<div class=track style="margin:9px 0;height:6px" title="${name} ${sec(v)}"><i style="background:${color};width:${v/max*100}%"></i></div>`).join('')}`:''}
    <small class="sub">${counts.length?counts.join(' · ')+(blocks.length?' · 分项耗时可能重叠':''):blocks.length?'分项耗时按各自区间并集统计，可能重叠':ev.length?'仅展示所选耗时指标':'未取得耗时记录'}</small></div>`;
}
function trace(r,environment){
  const failures=(r.events||[]).filter(e=>e.kind==='tool'&&['error','failed'].includes(e.status)).length;
  const picked=environment&&[environment.application,environment.mode,environment.model].filter(Boolean).join(' · ');
  const permission=({fullAccess:'完全访问',default:'默认',plan:'计划模式'})[r.permissionMode]||r.permissionMode;
  const metadata=[
    ['发题时选择',picked],['会话模式',r.mode],['会话模型',r.configuredModel],['请求模型',r.model],
    ['会话权限',permission],['已加载技能',(r.skills||[]).join('、')],['已调用连接器',(r.connectors||[]).join('、')]
  ].filter(([k,value])=>k!=='发题时选择'||value)
    .map(([k,value])=>esc(k)+'　<b>'+esc(value||'未取得')+'</b>').join('<br>');
  const ev=r.events||[];
  const slowest=ev.filter(e=>e.kind==='tool'&&Number.isFinite(e.ms)).sort((a,b)=>b.ms-a.ms)[0];
  const group=new Map();
  for(const e of ev.filter(e=>e.kind==='tool'))group.set(e.name,(group.get(e.name)||0)+1);
  const frequent=[...group].sort((a,b)=>b[1]-a[1])[0];
  const note=(slowest?'<br>最慢工具　<b>'+esc(slowest.name)+' · '+sec(slowest.ms)+'</b>':'')+
    (frequent&&frequent[1]>1?'<br>调用最多　<b>'+esc(frequent[0])+' · '+frequent[1]+' 次</b>':'');
  return `<div class=diag>${metadata}${failures?'<br>失败调用　<b>'+failures+' 次</b>':''}${note}</div>`+
    (ev.length?`<div class="answer scroll"><table class=events><tr><th>相对开始</th><th>调用</th><th>状态</th><th>耗时</th></tr>${ev.map(e=>`<tr><td>${sec(e.offsetMs)}</td><td><small>${e.kind==='tool'?'工具':'模型'}</small><br>${esc(e.name)}</td><td>${esc(({done:'已结束',waiting:'等待中',unknown:'未知',completed:'已结束',success:'成功',failed:'失败',error:'异常',running:'进行中'})[e.status]||e.status||'未知')}${e.businessCode?'<br><small>'+esc(e.businessCode)+'</small>':''}</td><td>${sec(e.ms)}</td></tr>`).join('')}</table></div><small>工具执行结束后，请以实际回答核对业务结果。</small>`:'<p class=soft>本次尚未取得调用记录。</p>');
}

function helper(t){
  const current=t.id===active, review=(!queue||manual)&&(!active||current)&&(!live.size||current);
  let hint=t.issue||t.hint||t.result?.error||'',actions='';
  if(t.state==='pending'&&t.risk)hint=t.risk;
  if(t.state==='match'&&t.noResend&&!hint)hint='正在核对已发出的题目，请勿重复发送。';
  if(t.state==='check'&&current){
    hint=t.risk||'请核对 WorkBuddy 中的应用、模式和模型，手动新建独立任务。';
    actions=B('prepare',t.risk?'已核对，转为手动发送':'准备手动发送','btn primary')+link('skip','跳过本题');
  }
  if(['match','uncertain','waiting','running'].includes(t.state)){
    if(t.state==='match'&&!t.session&&!t.noResend&&!choices.length){
      if(!hint)hint='请在 WorkBuddy 新建任务，只发送一次原题。返回后选择匹配的会话。';
      else if(!hint.includes('正在核对'))hint+=' 如未发送，请在对应的新任务中手动发送一次原题。';
      actions+=B('copyQ',I('copy')+'复制原题');
    }
    if(!hint)hint=t.state==='running'?'正在读取本次会话，等待 WorkBuddy 完成本题。':'请在 WorkBuddy 核对当前任务。';
    actions+=B('open','打开 WorkBuddy');
    if(review)actions+=B('recheck','核对结果','btn primary');
    if(current&&choices.length)actions+=choices.map((c,i)=>B('choose',`<span>关联 ${esc(when(c.startedAt))} · ${esc(c.mode||c.model||'新任务')}</span><small>${esc(c.session.slice(0,8))}</small>`,'picker','data-index="'+i+'"')).join('');
    if(review&&['uncertain','match','waiting'].includes(t.state))actions+=link('abandon','标为未取得');
  }
  if(t.state==='pending'&&!busy())actions+=link('skip','跳过本题');
  if(active&&active!==t.id)actions+=link('current','回到当前题');
  if(t.state==='sending')hint='正在核对工作模式并发送原题，请勿操作 WorkBuddy。';
  if(t.state==='failed'&&started(t)&&!busy())actions+=link('recheck','重新查找结果');
  return (hint?`<div class="notice ${['running','sending'].includes(t.state)?'info':''}">${esc(hint)}${actions?'<div class=actions>'+actions+'</div>':''}</div>`:actions?'<div class=actions>'+actions+'</div>':'');
}
function detail(){
  const t=run.tasks[selected],r=t.result||{};
  return `<article>${viewBar('detail')}<div class=meta>${status(t)}<span>${esc([t.row,r.mode||t.mode,r.model].filter(Boolean).join(' · '))}</span><span class=grow></span>${r.answer?B('copyA',I('copy')+'复制回答','soft'):''}</div>
  <h2 style="margin-top:13px">${esc(t.title||t.row)}</h2><div class=ask>${esc(t.question||'未找到完整题目')}</div>${helper(t)}${reviewBox(t)}
  <nav>${['原始回答','调用链路','参考答案'].map((title,i)=>B('tab',title,i===tab?'active':'','data-index="'+i+'"')).join('')}</nav>
  ${tab===1?trace(r,t.environment):tab===2?'<div class="plain answer">'+esc(t.expected||'这道题未提供参考答案。')+'</div>':r.answer?'<div class=answer>'+answerHTML(r.answer)+'</div>':'<small>'+(started(t)?'尚未取得本题回答。':'尚未发送。')+'</small>'}
  ${tab!==2&&t.result?metricTiles(t)+chart(r):''}</article>`;
}
function draw(reset=false){
  const top=$('article')?.scrollTop||0,y=$('.tasks')?.scrollTop||0, field=document.activeElement?.id==='search', end=$('#search')?.selectionStart;
  root.innerHTML=header()+(page==='setup'?setup():!run?`<div class=empty><div class=mark>${I('logo',22)}</div><h2>从第一份题集开始</h2><small>Excel、CSV 或 JSONL</small>${B('import',loading?'读取中…':'选择文件','btn primary big',loading?'disabled':'')}${link('setup','检查连接')}</div>`:`<div class=split>${left()}${view==='overview'?overview():detail()}</div>`);
  if($('.tasks')){
    $('.tasks').scrollTop=y;
    if(!reset)$('article').scrollTop=top;
    if(field){$('#search').focus();$('#search').setSelectionRange(end,end)}
  }
}
function select(i,auto=false){
  if(!(i>=0&&i<run.tasks.length))return;
  selected=i;tab=0;view='detail';
  if(auto){search='';filter=''}
  draw(true);
  $('.selected')?.scrollIntoView({block:'nearest'});
}
function openRun(obj) {
  clearReaders();firstBinding=null;run=obj;manual=false;
  search='';filter='';selected=0;tab=0;page='desk';view='detail';
  run.metrics=normMetrics(run.metrics);
  for(const t of run.tasks){if(!['pass','partial','fail'].includes(t.verdict))t.verdict='';t.note=typeof t.note==='string'?t.note:''}
  // A saved in-flight task is never eligible for automatic dispatch again.
  for(const t of run.tasks) {
    if(!finished(t)&&started(t)){
      t.noResend=true;t.state='uncertain';t.hint='上次运行已中断，请先核对原会话。本题不会自动重发。';
    } else if(t.state==='check')t.state='pending';
  }
  selected=Math.max(0,run.tasks.findIndex(t=>t.state==='uncertain'||t.state==='done'));
  draw(true);
}
async function pick(){
  if(busy()||loading)return;
  loading=true;draw();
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
  closeModal();
  const input=sample?{name:'首次连接 · 试跑',rows:[{row:'示例',title:'连接测试',question:env.sample,expected:'连接成功',risk:'',mode:'',issue:''}]}:preview;
  if(!input||busy())return;
  openRun({id:uuid(),name:input.name,sample,createdAt:Date.now(),limit:sample?1:8,metrics:defaultMetrics(),
    tasks:input.rows.map(t=>({...t,id:uuid(),state:t.issue?'invalid':'pending',verdict:'',note:''}))});
  preview=null;
  selected=Math.max(0,run.tasks.findIndex(t=>t.state==='pending'));
  await save();draw(true);
  await start(true);
}
function updateReady(){
  if(!$('#agree'))return;
  const hand=$('#manual').checked;
  const ok=env.running&&(env.ax||hand);
  $('#access').className='state '+(ok?'green':'warn');
  $('#access').innerHTML='<i class=dot></i>'+(!env.running?'WorkBuddy 未打开':hand?'手动发送':env.ax?'辅助功能已就绪':'辅助功能未就绪');
  $('#needAccess').hidden=ok;
  $('#needAccess').innerHTML=env.running?'自动发题需要允许 BuddyBench 使用辅助功能。 '+link('settings','前往设置')+'　'+link('refresh','重新检查'):
    (env.installed?link('open','打开 WorkBuddy'):link('install','安装 WorkBuddy'))+'　'+link('refresh','重新检查');
  $('#caps').hidden=hand||run.sample;
  for(const el of document.querySelectorAll('.route'))el.textContent=hand||el.dataset.risk?'本人处理':'自动';
  const go=$('[data-do=launch]');
  go.textContent=checkingTarget?'核对中…':'开始评测';
  go.disabled=checkingTarget||loading||!$('#agree').checked||!ok;
}
async function start(imported=false){
  if(busy()||loading&&!imported)return;
  const target=run;
  await readEnvironment();
  if(busy()||run!==target)return;
  const uncertain=run.tasks.findIndex(t=>started(t)&&!finished(t));
  if(uncertain>=0){select(uncertain,true);toast('请先核对上次发送的结果。');return}
  const todo=run.tasks.filter(t=>!started(t)&&['pending','check'].includes(t.state));
  if(!todo.length)return;
  const bad=run.tasks.filter(t=>t.issue);
  const modes=[...new Set(todo.map(t=>t.mode).filter(Boolean))];
  previewTarget={};
  const defaultMode=modes.join('、')||'沿用当前工作模式';
  const risk=todo.filter(t=>t.risk).length;
  const rows=todo.map(t=>`<details><summary><span class=cuts title="${esc(t.title||t.row)}">${esc(t.title||t.row)}</span>
    <small class="route ${t.risk?'warn':''}" data-risk="${t.risk?'yes':''}"></small></summary>
    <div class=question><small>${esc([t.row,t.mode].filter(Boolean).join(' · '))}</small><div class=plain>${esc(t.question)}</div>${t.risk?'<div class=warn>'+esc(t.risk)+'</div>':''}</div></details>`).join('');
  const invalid=bad.map(t=>`<div class="mini warn">${esc(t.row)}　${esc(t.issue)} · 已跳过</div>`).join('');
  dialog('开始评测 · '+todo.length+' 题',`<div class="state" id=access></div>
    <p class="sub modeLine">${esc(defaultMode)}　·　沿用当前模型</p>
    <div id=needAccess class=notice hidden></div>
    <div id=caps>
      <div class="row upper"><h3 class=grow>同时运行上限</h3><div class=segment role=radiogroup aria-label="同时运行上限">${caps.map(n=>`<label><input type=radio name=cap value="${n}" ${n===effective()?'checked':''}><span>${n} 题</span></label>`).join('')}</div></div>
      <p class="sub">每题独立会话，完成自动补题，限流时降低并行数。</p>
    </div>
    <div class="row reviewTop"><b class=grow>${imported?'已导入':'待运行'} ${todo.length} 题${bad.length?' · 跳过 '+bad.length+' 行':''}</b><small>${esc(batchName())}</small></div>
    <div class=reviewList>${invalid+rows}</div>
    <div class=metricSection><details class=metricPick><summary><b>评测指标</b><span class=metricSummary>${esc(metricSummary(run.metrics))}</span><span class=grow></span><small>展开调整</small></summary>
      <div class=metricPickBody>${metricPanel(run.metrics)}<p class="mini soft">只影响结果总览、逐题明细和导出，不改变发题、权限或取数。每批至少保留 1 项。</p></div></details></div>
    ${risk?'<div class="mini warn">'+risk+' 题需本人核对，自动队列将在这些题前暂停。</div>':''}
    <div class=checks><label><input type=checkbox id=agree>已核对原题和额度，评测期间不操作 WorkBuddy</label>
    <label class="mini soft"><input type=checkbox id=manual>逐题手动发送</label></div>`,B('launch','开始评测','btn primary','disabled'));
  const panel=$('.panel');
  panel.classList.add('startPanel');
  checkingTarget=!!(env.ax&&env.running);
  updateReady();
  if(checkingTarget){
    const info=await rpc('previewTarget');
    if(run!==target||panel!==$('.panel')||busy())return;
    checkingTarget=false;
    updateReady();
    if(!info?.id)return;
    previewTarget=info;
    const display=modes.map(m=>modeParts(m).filter(p=>p!==info.application).join(' · ')).filter(Boolean);
    $('.modeLine').textContent=[info.application,display.join('、')||info.mode||defaultMode,info.model||'沿用当前模型'].filter(Boolean).join('　·　');
  }
}
async function launch(){
  if(busy()||loading||checkingTarget||!$('#agree')?.checked||!env.running||(!env.ax&&!$('#manual').checked))return;
  manual=$('#manual').checked;
  run.metrics=normMetrics(run.metrics);
  run.limit=manual||run.sample?1:cap(Number($('[name=cap]:checked')?.value));
  run.effectiveLimit=run.rateCount?effective():run.limit;
  run.startedAt??=Date.now();delete run.endedAt;
  closeModal();
  queue=true;draw();
  const token=++epoch;
  firstBinding=run.tasks.find(t=>t.environment&&t.result&&t.state==='done')?.result||null;
  const items=[];
  for(const t of run.tasks){
    if(started(t)||!['pending','check'].includes(t.state))continue;
    if(manual||t.risk)break;
    items.push({id:t.id,q:t.question,mode:t.mode||''});
  }
  await save();
  if(token!==epoch||!queue)return;
  await rpc('authorizeBatch',{items,selection:previewTarget.id||''});
  if(token===epoch&&queue)await next();
}
// Revoking future sends leaves existing session readers intact. No WorkBuddy
// permission dialog, draft, or submitted request is automatically confirmed.
function release(attention=false){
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
  if(!choice)return '';
  if(choice.group&&(!r.groupVerified||r.groupID!==choice.groupID||r.groupName!==choice.group))
    return '未能核实本批会话的分组。';
  if(choice.mode&&(!r.modeID||!r.applicationID||!actual.includes(choice.mode)||!actual.includes(choice.application)))
    return '本次会话未能核实发题时的应用和工作模式。';
  if(!choice.model||modelKey(choice.model)!==modelKey(r.configuredModel))
    return '本次会话模型与发题时选择的模型不符或无法核实。';
  if(!r.permissionMode||firstBinding&&['applicationID','permissionMode','configuredModel'].some(key=>
      (r[key]||'')!==(firstBinding[key]||'')))
    return '本次会话的应用、模型或权限设置已变化或无法核实。';
  // Different modes are allowed only when requested. A mode's ID must
  // stay stable even when another mode occurs between the two rows.
  const prior=run.tasks.find(u=>u!==t&&u.environment&&u.environment.mode===choice.mode&&
    u.session&&u.result&&u.state!=='failed');
  if(prior&&prior.result.modeID!==r.modeID)return '同名工作模式的标识发生变化。';
  return '';
}
function reader(t,from=t.since){
  const j={t,from,ready:false,reading:false,timer:null};
  live.set(t.id,j);
  return j;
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
  run.rateCount=(run.rateCount||0)+1;
  run.effectiveLimit=Math.max(1,Math.floor(effective()/2));
  const delay=Math.max(Math.min(60000,5000*2**Math.min(4,run.rateCount-1)),r.retryAfterMs||0);
  run.backoffUntil=Math.max(run.backoffUntil||0,now+delay);
  t.limitAfter=run.effectiveLimit;
}
function wakeAfter(delay,v){
  clearTimeout(wake);
  wake=setTimeout(()=>{if(v===epoch&&queue){draw();guard(next)}},Math.min(delay,2147483000));
}
// One dispatcher owns the foreground composer. Do not open another tab
// until the previous exact first question, group and session are saved.
async function next(){
  if(!queue||active)return;
  if(pumping){pendingPump=true;return}
  pumping=true;
  const v=epoch;
  try{
    while(v===epoch&&queue&&!active){
      pendingPump=false;
      if([...live.values()].some(j=>!j.ready)||live.size>=effective())return;
      const i=run.tasks.findIndex(t=>!started(t)&&['pending','check'].includes(t.state));
      if(i<0){
        if(live.size)return;
        run.endedAt=Date.now();
        await release(true);draw();await save();toast('这批任务已结束。');return;
      }
      const t=run.tasks[i];
      if(t.risk||manual){
        if(live.size)return;
        active=t.id;choices=[];t.state='check';select(i,true);
        if(t.risk){await release(true);draw();await save()}else await prepare();
        return;
      }
      const delay=(run.backoffUntil||0)-Date.now();
      if(delay>0){wakeAfter(delay,v);return}
      await dispatch(t,v);
    }
  }finally{
    pumping=false;
    if(pendingPump&&queue){pendingPump=false;queueMicrotask(()=>guard(next))}
  }
}
async function dispatch(t,v){
  t.since=Date.now();t.hint='';t.state='sending';t.manual=false;
  const job=reader(t);draw();
  try{await save()}catch(e){
    if(running(job,v)){detach(t);t.state='pending';delete t.since}
    throw e;
  }
  if(!running(job,v))return;
  if(!queue||live.size>effective()||run.backoffUntil>Date.now()){
    detach(t);t.state='pending';delete t.since;draw();await save();return;
  }
  const {problem,environment,delivery}=await rpc('send',{id:t.id,text:t.question,mode:t.mode||''});
  if(!running(job,v))return;
  if(delivery==='blocked'&&problem){
    detach(t);t.state='pending';delete t.since;t.hint='本题未发送。'+problem;
    await release(true);select(run.tasks.indexOf(t),true);await save();return;
  }
  if(delivery==='drafted'&&problem){
    t.state='match';t.manual=true;t.hint=problem;active=t.id;
    await release(true);select(run.tasks.indexOf(t),true);await save();return;
  }
  if(delivery!=='sent'||problem||!environment?.model){
    await uncertain(t,problem||'发送状态不明，请先核对原会话。');return;
  }
  t.state='running';t.noResend=true;t.environment=environment;
  t.hint='正在核对本题的独立会话，请勿重复发送。';
  draw();await save();
  if(running(job,v))await scan(t,v);
}
async function prepare(){
  const t=focusJob();
  if(!t||t.state!=='check'||live.size)return;
  const v=epoch;
  t.state='match';t.manual=true;t.since=Date.now();t.hint='';
  const j=reader(t);
  draw();await save();
  if(running(j,v))later(j,v,2000);
}
async function recheck(t){
  if(!t.since||(queue&&!manual)||active&&active!==t.id||live.size&&!live.has(t.id))return;
  if(live.get(t.id)?.reading)return;
  detach(t);active=t.id;choices=[];t.hint='正在核对本次会话…';
  if(!t.session){t.manual=true;if(t.state!=='match')t.noResend=true}
  t.state=t.session?'running':'match';reader(t,Date.now());draw();
  await scan(t,epoch);
}
async function scan(t,v){
  const j=t&&live.get(t.id);
  if(!j||!running(j,v)||j.reading)return;
  j.reading=true;clearTimeout(j.timer);
  try{
    let candidates;
    try{candidates=await rpc('scan',{text:t.question,since:t.since,id:t.session||''})}
    catch(e){if(running(j,v))await uncertain(t,e.message||e);return}
    if(!running(j,v))return;
    candidates=candidates.filter(c=>c.session&&(!t.session||c.session===t.session)&&
      !run.tasks.some(other=>other.id!==t.id&&other.session?.toLowerCase()===c.session.toLowerCase()));
    if(!t.session&&candidates.length&&(t.manual||candidates.length>1)){
      choices=candidates;active=t.id;t.state='match';t.hint='找到 '+choices.length+' 个同题新会话，选择本次发送的那一个。';
      await release(true);select(run.tasks.indexOf(t),true);await save();return;
    }
    if(candidates.length===1){
      const result=candidates[0];
      const issue=bindingIssue(t,result);
      const changed=!t.session||JSON.stringify(t.result)!==JSON.stringify(result);
      t.session=result.session;t.result=result;t.state=result.state;t.hint=result.error||'';
      if(result.writeSuspected||t.state==='waiting'){
        detach(t);t.state='waiting';t.noResend=true;
        t.hint=t.hint||'请到 WorkBuddy 处理补充信息或操作确认后，再核对本题。';
        await release(true);select(run.tasks.indexOf(t),true);await save();return;
      }
      if(issue){
        t.noResend=true;
        if(result.state==='running'){await uncertain(t,issue+' 已暂停后续发题。');return}
        t.state='failed';t.hint=issue+' 已保留记录，请核对后再继续。';
      }else{
        if(queue&&t.environment&&!firstBinding)firstBinding=result;
        rateFeedback(t,result);
      }
      if(['done','failed'].includes(t.state)){
        if(t.state==='done'&&run.sample&&!/^[\s「“"‘]*连接成功[」”"’。！!\s.]*$/.test(result.answer||'')){
          t.state='failed';t.hint='已收到回答，但未取得预期的连接回执，请核对登录和模型。';
        }
        if(t.state==='done'){
          connectedThisLaunch=true;
          if(run.sample)sampleReceipt=run.id;
        }
        const halt=issue||t.risk||(t.state==='failed'&&!result.rateFailure);
        if(halt&&queue){await release(true);if(!running(j,v))return;select(run.tasks.indexOf(t),true)}
        if(!running(j,v))return;
        // Retain this slot until the final answer is durable.
        draw();await save();
        if(!running(j,v))return;
        detach(t);draw();
        if(queue)await next();
        return;
      }
      if(t.state!=='running'){await uncertain(t,'无法确认本题状态，请核对原会话。');return}
      if(changed||!j.ready){draw();await save()}
      if(!running(j,v))return;
      if(!j.ready){
        j.ready=true;
        if(queue)guard(next);
      }
    }else if(t.hint==='正在核对本次会话…'){
      t.hint='未找到匹配的记录，请检查是否在新任务中发送了相同的原题。';draw();
    }
    const timeout=t.session?1800000:t.manual?600000:90000;
    if(Date.now()-j.from>timeout){await uncertain(t,'等待超时，请检查登录状态和原会话。核对结果不会再次发送。');return}
    later(j,v,t.session?1600:t.manual?2200:400);
  }finally{j.reading=false}
}
async function uncertain(t,hint){
  detach(t);t.noResend=true;t.hint=hint;t.state='uncertain';
  await release(true);select(run.tasks.indexOf(t),true);await save();
}
async function stop(){
  closeModal();clearReaders();
  for(const t of run.tasks){
    if(!started(t)&&!finished(t))t.state='stopped';
    else if(started(t)&&!finished(t)){
      t.noResend=true;t.state='uncertain';t.hint='已停止后续发题。请核对原会话，已发出的任务可能仍在运行。';
    }
  }
  draw();await rpc('cancel');await save();
}

function csv(rows) {
  return rows.map(row=>row.map(value=>{
    let s=String(value??'');
    if(/^[\s\uFEFF]*[=+\-@＝＋－＠]/u.test(s))s="'"+s;
    return '"'+s.replace(/"/g,'""')+'"';
  }).join(',')).join('\r\n')+'\r\n';
}
const traceStatus={done:'已结束',waiting:'等待中',unknown:'未知',completed:'已结束',success:'成功',failed:'失败',error:'异常',running:'进行中'};
const REPORT_CSS=`
*{box-sizing:border-box}html{scroll-behavior:smooth}body{margin:0;background:#f5f6fa;color:#1c2434;font:14px/1.65 -apple-system,BlinkMacSystemFont,"PingFang SC","Microsoft YaHei",sans-serif}
.page{max-width:1060px;margin:0 auto;padding:34px 26px 56px}
.cover{background:linear-gradient(135deg,#4045c7,#6f73f2);border-radius:20px;color:#fff;padding:34px 36px 28px;box-shadow:0 14px 36px #3e43bb30}
.cover .eyebrow{font-size:12px;letter-spacing:.14em;text-transform:uppercase;opacity:.78;font-weight:600}
.cover h1{font-size:30px;line-height:1.25;letter-spacing:-.6px;margin:10px 0 8px;font-weight:700}
.cover .sub{opacity:.86;font-size:13px}
.cover .chips{display:flex;flex-wrap:wrap;gap:8px;margin-top:18px}
.cover .chip{background:#ffffff26;border:1px solid #ffffff33;border-radius:999px;padding:4px 11px;font-size:12px}
.toc{background:#fff;border:1px solid #e6e8ed;border-radius:14px;padding:15px 18px;margin:18px 0 6px}
.toc b{display:block;font-size:13px;color:#6a7183;margin-bottom:7px}
.toc nav{display:flex;flex-wrap:wrap;gap:6px 8px}
.toc a{display:inline-block;color:#3f45bd;text-decoration:none;background:#f2f3fd;border-radius:7px;padding:4px 9px;font-size:12px}
.toc a:hover{background:#e7e9fc}
h2{font-size:20px;letter-spacing:-.35px;margin:0}h3{font-size:14px;margin:0 0 8px;color:#444d65}
.sectionTitle{display:flex;align-items:baseline;gap:10px;margin:26px 2px 12px}.sectionTitle h2{font-size:17px}.sectionTitle small{color:#7a8194}
.summary{display:grid;grid-template-columns:repeat(auto-fit,minmax(158px,1fr));gap:11px}
.sumCard{background:#fff;border:1px solid #e6e8ed;border-radius:13px;padding:13px 15px;min-width:0}
.sumCard small{display:block;color:#6a7183;font-size:12px;margin-bottom:5px}
.sumCard b{display:block;font-size:18px;line-height:1.35;letter-spacing:-.2px;font-weight:650;font-variant-numeric:tabular-nums}
.sumCard span{display:block;color:#7a8194;font-size:11.5px;margin-top:5px;line-height:1.5}
.tableCard{background:#fff;border:1px solid #e6e8ed;border-radius:14px;overflow:auto;margin-top:4px}
table{border-collapse:collapse;width:100%;font-size:12.5px}
th,td{text-align:left;padding:10px 11px;vertical-align:top;border-bottom:1px solid #eef0f4}
thead th{background:#f8f9fc;color:#5f687d;font-weight:600;white-space:nowrap;position:sticky;top:0;font-size:12px}
tbody tr:last-child td{border-bottom:0}
td.num,.mono{font-variant-numeric:tabular-nums;white-space:nowrap}
.summaryTable{font-size:12px}.summaryTable th,.summaryTable td{padding:9px 8px;white-space:nowrap}.summaryTable td.qcell{white-space:normal;min-width:180px}.summaryTable a{color:#1c2434;text-decoration:none;font-weight:600}.summaryTable a:hover{color:#4c51dd}
.summaryTable .qcell small{display:block;color:#7a8194;font-size:11.5px;font-weight:400;margin-top:2px;max-width:210px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.arr{color:#9aa1b3;text-align:right;white-space:nowrap}
.q{background:#fff;border:1px solid #e6e8ed;border-radius:16px;padding:22px 24px 20px;margin-top:15px;scroll-margin-top:16px}
.qHead{display:flex;gap:12px;align-items:flex-start}.qNo{width:34px;height:34px;border-radius:10px;background:#eef0ff;color:#4c51dd;font-weight:700;font-size:12px;display:grid;place-items:center;flex:none;font-variant-numeric:tabular-nums}
.qHead h2{font-size:18px}.qMeta{display:flex;flex-wrap:wrap;gap:5px 10px;align-items:center;color:#7a8194;font-size:12px;margin-top:5px}
.metrics{display:grid;grid-template-columns:repeat(auto-fit,minmax(142px,1fr));gap:8px;margin:15px 0 4px}
.metric{border:1px solid #eef0f4;background:#fafbfd;border-radius:10px;padding:9px 11px;min-width:0}
.metric small{display:block;color:#7a8194;font-size:11px;margin-bottom:3px}.metric .val{font-size:13px;font-weight:600;line-height:1.5;overflow-wrap:anywhere}
.metric.wide{grid-column:1/-1}.metric .noteText{white-space:pre-wrap;font-weight:400;color:#3a4359}
.badge,.vbadge{display:inline-flex;align-items:center;border-radius:999px;font-size:11.5px;padding:2px 8px;font-weight:600;line-height:1.55;white-space:nowrap}
.muted{color:#7a8194}.small{font-size:12px}
.b-done,.v-pass{background:#e8f6f1;color:#0f7a5b}.b-failed,.v-fail,.b-bad{background:#fdecef;color:#a7273b}.b-running,.b-sending{background:#eef0ff;color:#3f45bd}.b-pending,.b-skip,.b-stopped{background:#f1f3f7;color:#657086}.b-waiting,.b-uncertain,.b-match,.b-check,.b-invalid,.v-partial{background:#fff4e2;color:#93600f}.v-none{background:#f1f3f7;color:#657086}.flag{padding:1px 6px;border-radius:5px;font-size:12px}.flag.bad{background:#fdecef;color:#a7273b}.flag.ok{background:#e8f6f1;color:#0f7a5b}.flag.warn{background:#fff4e2;color:#93600f}
.block{margin-top:16px}.question{background:#f6f7fb;border-radius:10px;padding:11px 14px;font-size:13px;line-height:1.7;white-space:pre-wrap;overflow-wrap:anywhere}
.answer{font-size:14px;line-height:1.85;color:#273048;white-space:normal;overflow-wrap:anywhere}.answer .answerText{white-space:pre-wrap}.answer .answerText+.scroll,.answer .scroll+.answerText{margin-top:11px}
.answer table{width:100%;margin:12px 0;border:1px solid #e6e8ed;border-radius:8px;overflow:hidden;border-collapse:collapse}.answer th,.answer td{padding:7px 11px;border-top:1px solid #e6e8ed;text-align:left}.answer th{background:#f8f9fb;color:#5f687d;font-weight:500;border-top:0}.answer .scroll{overflow:auto}
.notice{background:#fff6e6;color:#86530b;border-radius:9px;padding:9px 12px;font-size:12.5px;margin-top:12px;line-height:1.6}
.fold{margin-top:15px;border-top:1px solid #eef0f4;padding-top:11px}.fold summary{cursor:pointer;color:#4c51dd;font-size:12.5px;font-weight:600;list-style:none;display:flex;align-items:center;gap:6px}.fold summary::-webkit-details-marker{display:none}.fold summary:before{content:"▸";font-size:11px}.fold[open] summary:before{content:"▾"}.fold .plain,.fold table{margin-top:10px}.plain{white-space:pre-wrap;overflow-wrap:anywhere;font-size:13px;line-height:1.75;color:#3a4359}
.fold table{font-size:12px}.fold th,.fold td{padding:7px 9px}.fold td.num{text-align:right}.code{font-size:11px;color:#a7273b;background:#fdecef;border-radius:4px;padding:0 4px;margin-left:4px}
.back{text-align:right;margin-top:12px}.back a{color:#7a8194;font-size:11.5px;text-decoration:none}.back a:hover{color:#4c51dd}
.foot{color:#8a91a3;font-size:11.5px;line-height:1.7;margin-top:22px;text-align:center}
@media(max-width:700px){.page{padding:16px 12px 34px}.cover{padding:24px 20px}.cover h1{font-size:24px}.q{padding:17px 15px}.metrics{grid-template-columns:repeat(auto-fit,minmax(126px,1fr))}}
@media print{body{background:#fff}.page{max-width:none;padding:0}.cover{box-shadow:none;background:#4045c7!important;-webkit-print-color-adjust:exact;print-color-adjust:exact}.toc{display:none}.q{border-color:#dfe2e8;break-inside:auto}.fold{margin-top:8px}.back{display:none}a{color:inherit}}
`;
function reportBadge(t){const [tone,icon]=tag(t);return `<span class="badge b-${t.state==='done'?'done':t.state==='failed'?'failed':['running','sending'].includes(t.state)?'running':['waiting','uncertain','match','check','invalid'].includes(t.state)?'waiting':'pending'}">${esc(stateText[t.state]||t.state)}</span>`}
function reportMetricCell(t,id){
  if(id==='note')return t.note?`<div class="noteText">${esc(t.note)}</div>`:'<span class="muted">—</span>';
  if(id==='verdict'){const v=t.verdict||'';return `<span class="vbadge v-${v||'none'}">${esc(verdictText[v]||'未评')}</span>`}
  return metricCell(t,id);
}
function reportTrace(r){
  const ev=r.events||[];
  if(!ev.length)return '<p class="muted small" style="margin-top:14px">本次未取得调用记录。</p>';
  return `<details class=fold><summary>调用链 · ${ev.length} 条</summary><div class="scroll"><table class="events"><thead><tr><th>相对开始</th><th>类型</th><th>调用</th><th>状态</th><th class="num">耗时</th></tr></thead><tbody>${ev.map(e=>`<tr><td class=num>${esc(sec(e.offsetMs))}</td><td>${e.kind==='tool'?'工具':'模型'}</td><td>${esc(e.name)}${e.businessCode?`<span class="code">${esc(e.businessCode)}</span>`:''}</td><td>${esc(traceStatus[e.status]||e.status||'未知')}</td><td class=num>${esc(sec(e.ms))}</td></tr>`).join('')}</tbody></table></div></details>`;
}
function reportSection(t,index,ids){
  const r=t.result||{}, mets=ids.map(id=>`<div class="metric${id==='note'?' wide':''}"><small>${esc(METRIC_BY_ID[id].label)}</small><div class="val">${reportMetricCell(t,id)}</div></div>`).join('');
  const meta=[t.row, r.mode||t.mode, r.model].filter(Boolean).map(v=>`<span>${esc(v)}</span>`).join('');
  return `<section class="q" id="q${index+1}"><div class=qHead><div class=qNo>${String(index+1).padStart(2,'0')}</div><div class=grow><h2>${esc(t.title||t.row||'第 '+(index+1)+' 题')}</h2><div class=qMeta>${reportBadge(t)}${meta}</div></div></div>
  <div class=metrics>${mets}</div>
  ${t.issue||t.hint||r.error?`<div class=notice>${esc(t.issue||t.hint||r.error)}</div>`:''}
  <div class=block><h3>原题</h3><div class=question>${esc(t.question||'')}</div></div>
  <div class=block><h3>实际回答</h3>${r.answer?`<div class=answer>${answerHTML(r.answer)}</div>`:'<p class="muted">尚未取得本题回答。</p>'}</div>
  ${t.expected?`<details class="fold ref"><summary>参考答案</summary><div class="plain">${esc(t.expected)}</div></details>`:''}
  ${reportTrace(r)}
  <div class=back><a href="#top">返回目录 ↑</a></div></section>`;
}
function reportHTML(){
  const ids=normMetrics(run.metrics), first=run.tasks.find(t=>t.environment&&t.result)||run.tasks[0]||{}, env=first.environment||{};
  const name=run.name||'未命名评测', valid=run.tasks.filter(t=>t.state!=='invalid'), done=valid.filter(t=>t.state==='done');
  const range=run.startedAt&&run.endedAt?when(run.startedAt)+' – '+when(run.endedAt):run.startedAt?'开始于 '+when(run.startedAt):'';
  const chips=[env.application,env.mode,env.model,run.limit?'同时运行上限 '+cap(run.limit)+' 题':'',range,`导出 ${when(Date.now())}`].filter(Boolean).map(v=>`<span class=chip>${esc(v)}</span>`).join('');
  const nav=run.tasks.map((t,i)=>`<a href="#q${i+1}">${String(i+1).padStart(2,'0')} ${esc(t.title||t.row||'第 '+(i+1)+' 题')}</a>`).join('');
  const head=ids.map(id=>{const m=METRIC_BY_ID[id];return `<th title="${esc(m.label+'：'+m.desc)}">${esc(m.short+(m.kind==='duration'?'（秒）':''))}</th>`}).join('');
  const table=run.tasks.map((t,i)=>`<tr><td>${String(i+1).padStart(2,'0')}</td><td class=qcell><a href="#q${i+1}">${esc(t.title||t.row||'第 '+(i+1)+' 题')}</a><small>${esc(t.question||'')}</small></td><td>${reportBadge(t)}</td>${ids.map(id=>`<td class="mono">${reportMetricCell(t,id)}</td>`).join('')}<td class=arr>↓</td></tr>`).join('');
  const summary=summaryData(ids).map(c=>`<div class=sumCard><small>${esc(c.label)}</small><b>${esc(c.value)}</b>${c.note?`<span>${esc(c.note)}</span>`:''}</div>`).join('');
  return `<!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>${esc(name)} · BuddyBench 评测报告</title><style>${REPORT_CSS}</style></head><body><div class=page id=top>
  <header class=cover><div class=eyebrow>BuddyBench · 评测报告</div><h1>${esc(name)}</h1><div class=sub>共 ${run.tasks.length} 题 · 已完成 ${done.length} 题 · 使用 ${ids.length} 项指标</div><div class=chips>${chips}</div></header>
  <div class=toc><b>题目导航</b><nav>${nav}</nav></div>
  <div class=sectionTitle><h2>批次汇总</h2><small>仅统计有效题目，未取得的数据不计入平均值</small></div><div class=summary>${summary}</div>
  <div class=sectionTitle><h2>结果总览</h2><small>按原题顺序 · 点击标题查看逐题详情</small></div><div class=tableCard><table class=summaryTable><thead><tr><th>#</th><th>题目</th><th>状态</th>${head}<th></th></tr></thead><tbody>${table}</tbody></table></div>
  <div class=sectionTitle><h2>逐题详情</h2><small>${esc(ids.map(id=>METRIC_BY_ID[id].label).join('、'))}</small></div>${run.tasks.map((t,i)=>reportSection(t,i,ids)).join('')}
  <p class=foot>由 BuddyBench ${VERSION} 在本机生成 · 回答和备注可能包含业务数据，请确认后分享</p>
  </div></body></html>`;
}
async function output(format,template=false) {
  closeModal();
  let text;
  if(template)text=csv([['标题','问题','参考答案','工作模式'],['加法示例','请计算 17 加 25 的结果，只回复数字。','42','']]);
  else {
    const ids=normMetrics(run.metrics);
    const report=run.tasks.map(t=>{
      const r=t.result||{};
      return {rateLimited:!!(r.rateLimited||t.limitAfter),limitAfter:t.limitAfter,row:t.row,title:t.title,question:t.question,expected:t.expected,requestedMode:t.mode,session:t.session||'',environment:t.environment||{},
        applicationID:r.applicationID||'',modeID:r.modeID||'',configuredModel:r.configuredModel||'',
        permissionMode:r.permissionMode||'',connectors:r.connectors||[],state:stateText[t.state],reason:t.issue||t.hint||r.error||'',answer:r.answer??'',mode:r.mode??'',model:r.model??'',startedAt:r.startedAt,firstMs:r.firstMs,totalMs:r.totalMs,modelMs:r.modelMs,toolMs:r.toolMs,waitMs:r.waitMs,skills:r.skills||[],events:r.events||[],verdict:t.verdict||'',note:t.note||''};
    });
    if(format==='json')text=JSON.stringify({version:VERSION,name:run.name,createdAt:run.createdAt,exportedAt:Date.now(),
        startedAt:run.startedAt,endedAt:run.endedAt,limit:run.limit,effectiveLimit:run.effectiveLimit,rateCount:run.rateCount||0,metrics:ids,tasks:report},null,2);
    else if(format==='html')text=reportHTML();
    else text=csv([
      ['来源','标题','问题','状态',...ids.map(id=>csvHeader(METRIC_BY_ID[id])),'实际回答','参考答案','说明','普通会话编号'],
      ...run.tasks.map(t=>{const r=t.result||{};return [t.row,t.title,t.question,stateText[t.state],...ids.map(id=>csvMetric(t,id)),r.answer??'',t.expected||'',t.issue||t.hint||r.error||'',t.session||'']})
    ]);
  }
  if(await rpc('export',{format,template,text}))toast(template?'样表已保存':format==='html'?'评测报告已导出':'结果已导出');
}
function exportOption(action,title,desc){
  return `<button type=button class=picker data-do="${action}"><span><b style="display:block">${title}</b><small style="display:block;white-space:normal;margin-top:3px">${desc}</small></span><span class=blue style="font-size:20px;line-height:1">→</span></button>`;
}
const actions={
  close:closeModal,refresh:readEnvironment,open:()=>rpc('open'),settings:()=>rpc('settings'),install:()=>rpc('install'),
  sample:()=>accept(true),import:pick,accept:()=>accept(),template:()=>output('csv',true),
  desk:()=>{page='desk';draw()},setup:async()=>{page='setup';await readEnvironment()},
  start:()=>start(),launch,prepare,
  current:()=>select(run.tasks.indexOf(focusJob()),true),
  select:i=>select(i),pick:i=>select(i),tab:i=>{tab=i;draw(true)},
  view:i=>{view=i?'detail':'overview';tab=0;draw(true);$('article')?.scrollTo(0,0)},
  metrics:()=>{if(!run)return;const ids=normMetrics(run.metrics);dialog('评测指标',`<p class=sub>当前：<b class=metricSummary>${esc(metricSummary(ids))}</b>。选择要展示和导出的指标，调用链与 JSON 仍保留完整记录。</p><div class=metricPickBody>${metricPanel(ids)}</div>`,B('saveMetrics','保存指标','btn primary'))},
  metricPreset:i=>{
    const p=PRESETS[i],panel=$('.panel');if(!p||!panel)return;
    panel.querySelectorAll('input[name=metric]').forEach(el=>{el.checked=p.ids.includes(el.value)});
    syncMetricPanel(panel,p.ids);
    if(panel.classList.contains('startPanel')&&run){run.metrics=normMetrics(p.ids);save().catch(()=>{})}
  },
  saveMetrics:async()=>{
    const panel=$('.panel');if(!panel||!run)return;
    const ids=[...panel.querySelectorAll('input[name=metric]:checked')].map(el=>el.value);
    if(!ids.length){toast('至少保留 1 项评测指标');return}
    run.metrics=normMetrics(ids);closeModal();draw(true);await save();toast('评测指标已更新');
  },
  pause:async()=>{await release();draw();toast('已暂停补题，继续收集已发出的回答。')},
  stop:async()=>{await release();draw();dialog('停止这批评测？','<p>停止后不再发送剩余题目。已发送的任务可能仍在执行，需要终止时请到 WorkBuddy 操作。</p>',B('end','停止队列','btn primary'))},
  end:stop,
  skip:async()=>{
    const t=run.tasks[selected];
    if(started(t)||t.issue||live.size||queue||active&&active!==t.id)return;
    t.state='skip';active=null;draw();await save();if(queue)await next()
  },
  recheck:()=>recheck(run.tasks[selected]),
  choose:async i=>{
    const t=focusJob(),c=choices[i];if(!t||!c||t.session)return;
    t.session=c.session;choices=[];await save();await recheck(t)
  },
  abandon:()=>dialog('结束本题的结果核对？','<p>本题会标记为未取得，原任务可能仍在运行。请确认已在 WorkBuddy 核对。</p>',B('mark','标为未取得','btn primary')),
  mark:async()=>{closeModal();const t=run.tasks[selected];if(!['uncertain','match','waiting'].includes(t.state))return;detach(t);t.state='failed';t.hint='未取得确定结果，请检查原会话。';await release();draw();await save()},
  copyA:async()=>{if(await rpc('copy',{text:run.tasks[selected].result.answer}))toast('已复制回答原文')},
  copyQ:async()=>{if(await rpc('copy',{text:run.tasks[selected].question}))toast('已复制原题，请在新任务中发送一次。')},
  export:()=>{
    if(!run)return;
    const ids=normMetrics(run.metrics);
    dialog('导出评测结果',`<p class=sub><b>${esc(run.name)}</b> · 已选 ${ids.length} 项指标：${esc(ids.map(id=>METRIC_BY_ID[id].label).join('、'))}</p>
      <p class="mini soft" style="margin:8px 0 4px">回答可能包含业务数据，请保存在可信位置。三种格式共用同一套指标选择。</p>
      <div class=exportList>
        ${exportOption('csv','结果表 CSV','一行一题，只含已选指标；耗时按秒输出，适合放进表格对照。')}
        ${exportOption('html','评测报告 HTML','单文件离线报告，含批次汇总、结果表和逐题回答，适合直接查看与分享。')}
        ${exportOption('json','完整数据 JSON','保留全部原始指标、调用事件和批次配置，适合复核与二次分析。')}
      </div>`);
  },
  csv:()=>output('csv'),html:()=>output('html'),json:()=>output('json'),
  history:async()=>{
    if(busy()||loading)return;
    runs=await rpc('list');
    dialog('本机记录','<div class=limited>'+runs.map((r,i)=>B('load',`<span>${esc(r.name)}</span><small>${esc(when(r.time))}</small>`,'picker','data-index="'+i+'"')).join('')+'</div>');
  },
  load:async i=>{if(!busy()&&!loading){closeModal();openRun(await rpc('load',{id:runs[i].id}))}}
};
document.addEventListener('click',e=>{
  const b=e.target.closest('[data-do]');
  if(!b||b.disabled||overlay.childNodes.length&&!overlay.contains(b))return;
  guard(()=>actions[b.dataset.do]?.(Number(b.dataset.index)));
});
document.addEventListener('keydown',e=>{if(e.key==='Escape')closeModal()});
document.addEventListener('input',e=>{
  if(e.target.id==='search'){search=e.target.value;$('.tasks').innerHTML=tasks()}
  if(e.target.id==='note'){
    const t=run?.tasks[selected];if(!t)return;
    t.note=e.target.value;clearTimeout(noteTimer);
    noteTimer=setTimeout(()=>{save().catch(err=>toast('保存失败：'+(err.message||err)))},500);
  }
});
document.addEventListener('change',e=>{
  if(['agree','manual'].includes(e.target.id))updateReady();
  if(e.target.id==='filter'){filter=e.target.value;$('.tasks').innerHTML=tasks()}
  if(e.target.name==='metric'){
    const panel=e.target.closest('.panel');if(!panel)return;
    const ids=[...panel.querySelectorAll('input[name=metric]:checked')].map(el=>el.value);
    if(!ids.length){e.target.checked=true;toast('至少保留 1 项评测指标');return}
    const picked=normMetrics(ids);
    syncMetricPanel(panel,picked);
    if(panel.classList.contains('startPanel')&&run){run.metrics=picked;save().catch(()=>{})}
    return;
  }
  if(e.target.name==='verdict'){
    const t=run?.tasks[selected];if(!t)return;
    t.verdict=e.target.value;
    save().catch(err=>toast('保存失败：'+(err.message||err)));
    return;
  }
  if(e.target.id==='note'){
    clearTimeout(noteTimer);
    const t=run?.tasks[selected];if(!t)return;
    t.note=e.target.value;
    save().catch(err=>toast('保存失败：'+(err.message||err)));
  }
});
guard(async()=>{
  env=await rpc('env');
  runs=await rpc('list');
  if(runs.length)openRun(await rpc('load',{id:runs[0].id}));else draw();
});
