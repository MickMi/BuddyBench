'use strict';

// Entirely fictitious and kept out of the application bundle. Expected totals are checked by
// Tests/insights.js. The fixture can be opened in the same renderer as a local run.
function exampleRun(){
  const base=Date.parse('2026-12-26T10:00:00+08:00');
  const seq=(first,last)=>Array.from({length:last-first+1},(_,i)=>first+i);
  const groups=[
    ['商品列表','/channels/ec/product/list/get',[...seq(1,36),39,40,41,42,58,63],18,[1,5,9,10,20,63],[]],
    ['经营概览','/channels/ec/compass/shop/overall/get',[1,2,5,9,10,20,...seq(25,36),...seq(43,55),63,81,85,90],15,[5,9,20,63,81],[25]],
    ['批量查库存','/channels/ec/product/stock/batchget',[5,14,58,81,97,...seq(50,57),...seq(64,79)],21,[14,58,81,97],[51,52]],
    ['商品数据分析','/channels/ec/compass/shop/product/analysis',[2,3,6,7,8,11,12,13,14,15,16,17,18,19,20,21,22,37,42,58],20,[12,37,42,58,2,6,11,14],[17,18]]
  ];
  const amounts=[2,3,6,7,8,42,11,13];
  const task=(n)=>{
    const at=base+n*2900,failed=[37,63,81,97].includes(n),events=[],rank=amounts.indexOf(n);
    const merchant=n<=80?'商家 '+([12,42,15,16,26,34,44,51,67,71].includes(n)?'A':String.fromCharCode(66+(n%(n<=32?5:7)))):null;
    const picked=groups.filter(g=>g[2].includes(n));
    const intents=rank>=0?['成交金额排名']:picked.length?[picked.at(-1)[0]]:n%4?['经营问答']:[];
    const question=rank>=0?'昨天按成交金额排名，前三个商品分别是什么？':
      n===37?'看一下近七天商品转化趋势，有哪些波动？':n===12?'帮我对比近三天的商品成交人数。':
      n===58?'上周的商品成交金额和上上周相比怎么样？':
      picked.length?['店里的在售商品有多少款？','昨天店铺整体成交情况怎么样？','帮我查一下这批商品还剩多少库存。','昨天各款商品的成交趋势怎么样？'][groups.indexOf(picked.at(-1))]:
      ['退款率怎么计算？','帮我解释一下成交人数的统计口径。','店铺体验分有哪些组成项？','怎么查看商品的曝光趋势？'][n%4];
    const total=n===42?18000:n===37?45000:n===12?32500:n===58?28600:7000+(n*1937%9500);
    const first=n===42?15000:total-1300;
    const add=(kind,name,offsetMs,ms,other={})=>events.push({kind,name,at:at+offsetMs,offsetMs,ms,
      id:'q'+n+'-'+events.length,status:'done',source:'示例记录',...other});
    const model=(from,dur,inputTokens,outputTokens)=>add('model','示例模型',from,dur,{ttftMs:400,inputTokens,outputTokens});
    model(0,n===42?2000:1000,800,120);
    if(n===42){model(5800,1200,900,80);model(9100,8900,1100,160)}
    else model(n===37?44000:total-2200,n===37?1000:2200,720,125);
    const loaded=n<=46&&n!==37;
    if(loaded&&n!==42)add('tool','加载技能',1000,250,{toolName:'Skill',skill:'经营分析',version:'1.2'});
    if(n<=32){
      add('skill','经营分析',1250,total-3550,{version:'1.2',status:[1,5,9].includes(n)?'failed':[18,21].includes(n)?'unknown':'done'});
      if(n<=8)add('skill','经营分析',1500,600,{version:'1.2'});
    }
    if(n===37)for(let i=0;i<3;i++)add('tool',['查询工具目录','查询接口说明','读取时间范围'][i],1000+i*800,670);
    let count=0;
    for(const [name,path,ids,double,errors,missing] of picked){
      const analysis=name==='商品数据分析',num=ids.indexOf(n)<double?2:1;
      for(let i=0;i<num;i++){
        const bad=errors.includes(n)&&(i===0||analysis&&[12,58].includes(n));
        const unknown=missing.includes(n)&&i===0;
        const code=bad?(analysis?([12,37,42,58].includes(n)?'10001':n===14?null:'41002'):'40003'):unknown?null:'0';
        const sort=analysis?(rank>=6?null:rank===4||rank===5?'成交件数':'成交金额'):null;
        const status=bad?'failed':unknown?'unknown':'success';
        const message=bad?(code==='10001'?'开始日期不能晚于结束日期':code==='41002'?'未提供必要的指标参数':'本次查询未获授权'):null;
        const [offset,ms]=n===42?[[2000,3000],[4000,1800],[7000,2100]][count]:
          n===37?[[3500,1200],[5000,39000]][count]:
          [1500+count*510,350+(n*43+count*57)%480];
        const params=analysis?[(code==='10001'?'开始日期=2026-12-26':'开始日期=2026-12-25'),'结束日期=2026-12-25',
          sort?'排序='+sort:'','方向=降序','数量=3'].filter(Boolean).join(' · '):'数量=3 · 页码=1';
        const result=sort==='成交件数'?'帆布包 58 件\n随行杯 43 件\n折叠伞 31 件':
          name==='批量查库存'?'可用库存 120、98、62 件':name==='商品列表'?'帆布包、随行杯、折叠伞':'成交金额合计 6,240 元';
        const api={connector:'minishop-connector',path,parameters:params,sort,status,code,message,
          reason:unknown?'已发起，回执未取得':code?'errcode='+code:'success=false',
          shop:'业务店铺 '+(n%2?'A':'B')};
        if(!bad&&!unknown)Object.assign(api,{count:3,fields:analysis?['商品名称',sort||'成交金额']:['商品名称','可用库存'],response:result});
        add('tool','CommApiCall',offset,ms,{api,toolName:'CommApiCall',httpStatus:unknown?null:'200',
          receiptAt:unknown?null:at+offset+ms,sourceSkill:n<=10?'经营分析':null});
        count++;
      }
    }
    events.sort((a,b)=>a.at-b.at);
    const sentAt=at-300,preparedAt=sentAt-1200;
    return {number:n,id:'example-'+n,row:'日常巡检 · 第 '+(n+1)+' 行',title:intents[0]||'未标注',question,
      state:failed?'failed':'done',merchant,intents,store:merchant?'来源店铺 '+merchant.at(-1):null,planned:true,
      environment:{application:'示例小店',mode:'经营分析',model:'示例模型'},clientVersion:'示例客户端',parallelLimit:8,
      mode:'经营分析',session:'模拟会话-'+n,delivery:'sent',queuedAt:base,preparedAt,sentAt,confirmedAt:at+200,checkedAt:at+total+30,
      schedule:[{at:base,kind:'queue',label:'入队'},{at:preparedAt,kind:'prepare',label:'准备发题'},
        {at:sentAt,kind:'sent',label:'提交原题'},{at:at+200,kind:'confirmed',label:'核实原会话'}],
      context:rank>=0?{askedAt:'2026-12-26',timezone:'Asia/Shanghai',period:'昨天',subject:'商品',metric:'成交金额',unit:'元'}:{},
      result:{state:failed?'failed':'done',mode:'示例小店 · 经营分析',model:'示例模型',permissionMode:'只读示例',
        startedAt:at,endedAt:at+total,firstAt:failed?null:at+first,firstMs:failed?null:first,totalMs:total,
        skills:loaded?['经营分析']:[],account:'账号 A',events,coverage:{api:true,tool:true,model:true,skillLoad:true,skill:n<=32},
        error:failed?'首轮异常结束，未取得可见回答。':'',finishReason:failed?'error':'end_turn',
        answer:failed?'':n===42?'按成交件数排序，前三名是帆布包 58 件、随行杯 43 件和折叠伞 31 件。':
          n===12||n===58?'查询的日期范围有误，请确认起止日期。':picked.length?'查询已结束，请核对返回内容。':'已收到你的问题。'}};
  };
  return {id:'00000000-0000-4000-8000-000000000000',name:'小店日常巡检 · 示例数据',limit:8,effectiveLimit:8,
    startedAt:base,endedAt:base+320000,tasks:seq(1,100).map(task)};
}
