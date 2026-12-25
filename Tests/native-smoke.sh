#!/bin/bash
# Build a separate local launch probe with the same WebKit host and a temporary run store.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d /private/tmp/BuddyBenchNative.XXXXXXXX)
app="$tmp/Probe.app"
mkdir -p "$app/Contents/Resources" "$app/Contents/MacOS"
cp Resources/{index.html,app.js,style.css} "$app/Contents/Resources/"
cp Info.plist "$app/Contents/"
plutil -replace CFBundleIdentifier -string local.buddybench.launchprobe "$app/Contents/Info.plist"
sed -e 's@let base = try fm.url(.*@let base = URL(fileURLWithPath:CommandLine.arguments[1])@' -e '/^application.run()/d' Sources/main.swift > "$tmp/main.swift"
grep -qF 'let base = URL(fileURLWithPath:CommandLine.arguments[1])' "$tmp/main.swift"
driver=Sources/Driver.swift
flag=LAUNCH_PROBE
if [[ "${1:-}" == "--queue" ]]; then
  driver=Tests/SessionFixture.swift
  flag=QUEUE_PROBE
  sed 's@Trace.scan(question:text,since:since,session:id)@Trace.scan(question:text,since:since,session:id,root:Driver.root)@' "$tmp/main.swift" > "$tmp/isolated.swift"
  grep -qF 'session:id,root:Driver.root)' "$tmp/isolated.swift"
  cp "$tmp/isolated.swift" "$tmp/main.swift"
fi
cat >> "$tmp/main.swift" <<'SWIFT'
private var timeout = 35
private func checkWindow() {
    DispatchQueue.main.asyncAfter(deadline:.now()+0.4) {
        timeout -= 1
        if timeout <= 0 { print("FAIL: local app could not show initial screen"); exit(2) }
        guard let browser = controller.view else { checkWindow(); return }
        browser.evaluateJavaScript("Boolean(document.querySelector('.setup') && document.querySelector('[data-do=sample]'))") { ok,err in
            guard (ok as? Bool) == true else { checkWindow(); return }
            #if QUEUE_PROBE
            let js = """
            const reject = async (op,fields)=>{
              try { await rpc(op,fields); return false } catch { return true }
            };
            const item={id:uuid(),mode:'经营分析',q:'查询销量'};
            await rpc('save',{run:{id:uuid(),name:'授权检查',tasks:[{...item,question:item.q,state:'pending'}]}});
            if(!await reject('authorizeBatch',{items:[{...item,q:'库存 +1'}]}))throw Error('unsafe grant');
            await rpc('authorizeBatch',{items:[item]});
            if(!await reject('send',{id:item.id,mode:'素材',text:item.q}))throw Error('wrong mode');
            await rpc('release');
            if(!await reject('send',{id:item.id,mode:item.mode,text:item.q}))throw Error('expired grant');
            preview={name:'离线队列',rows:Array.from({length:100},(_,i)=>i%2?'查看成交':'查询销量').map((question,i)=>({
              question,row:String(i),title:'第 '+i+' 题',mode:'经营分析',risk:'',expected:'参考',issue:''
            }))};
            await accept();if(!$('#agree') || $('[name=cap]:checked').value!=='8')throw Error('missing review');$('#agree').checked=true;await launch();
            for(let i=0;i<600&&busy();i++)await new Promise(ok=>setTimeout(ok,100));
            await saving;
            const stored=await rpc('load',{id:run.id});
            if(busy()||stored.limit!==8||stored.tasks.length!==100||new Set(stored.tasks.map(t=>t.session)).size!==100)
              throw Error('unexpected queue or session count');
            for(const [i,t] of stored.tasks.entries()){
              if(t.result?.groupID!==stored.verifiedGroupID || !t.result?.groupVerified || t.environment.groupID!==stored.tasks[0].result.groupID ||
                 t.result.groupName!==t.environment.group)throw Error('group mismatch '+JSON.stringify(t));
              if(t.state!=='done'||t.result?.answer!=='结果 '+(i+1)||t.result?.totalMs!==3||
                 t.result?.mode!=='示例小店 · 经营分析'||t.result?.model!=='hy4.1-flash')
                throw Error('wrong result for '+i+' '+t.state);
            }
            if(!await reject('authorizeBatch',{items:[{...item,id:stored.tasks[0].id}]}))throw Error('replay');
            const first=stored.tasks[0];
            const tampered=JSON.parse(JSON.stringify(stored));
            tampered.tasks[0].environment.groupID=uuid();
            await rpc('save',{run:tampered});
            if(!await reject('scan',{text:first.question,since:first.since,id:first.session}))throw Error('cross-group result');
            await rpc('save',{run:stored});
            return true;
            """
            #else
            let js = """
            await window.refreshEnv();
            const run={id:crypto.randomUUID(),name:'本地测试',tasks:[]};
            await rpc('save',{run});
            const all=await rpc('list'), restored=await rpc('load',{id:run.id});
            return all.length===1 && restored.name === run.name && Boolean(env.sample) && !document.querySelector('.panel');
            """
            #endif
            browser.callAsyncJavaScript(js,arguments:[:],in:nil,in:.page) { result in
                switch result {
                case .success(let value):
                    guard value as? Bool == true else { print("FAIL: store"); exit(3) }
                    #if QUEUE_PROBE
                    print("Native WebKit queue, simulated client, peak 8, fifth unlocks ninth, 100 sessions in a verified group, SQLite scan, final answer, authorization and replay checks OK")
                    #else
                    print("Native WebKit launch, connection page, real bridge, isolated save/list/load OK")
                    #endif
                    exit(0)
                case .failure(let e):
                    print("FAIL: \(e)");exit(4)
                }
            }
        }
    }
}
checkWindow()
application.run()
SWIFT
xcrun swiftc -swift-version 5 -module-cache-path "$tmp/cache" -D "$flag" "$driver" Sources/{Trace,Importer}.swift "$tmp/main.swift" -o "$app/Contents/MacOS/BuddyBench"
codesign -s - "$app"
"$app/Contents/MacOS/BuddyBench" "$tmp"
