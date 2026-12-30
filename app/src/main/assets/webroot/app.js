'use strict';
const $=id=>document.getElementById(id);
const RATES=[60,90,120,144,165];
const valid=s=>/^1280x2800-(60|90|120|144|165)$/.test(s);
let modes=[],target='',active='',choice='1280x2800-120',state='',busy=false,seq=0,ltpoEnabled=false;
function run(arg){
 if(!/^(status|pause|resume|ltpo-status|ltpo-enable|ltpo-disable|set 1280x2800-(60|90|120|144|165))$/.test(arg))throw Error('无效操作');
 if(!window.ksu||typeof window.ksu.exec!=='function')throw Error('请从 DaddyFox 应用打开本页面');
 return new Promise((resolve,reject)=>{const id='gt7t9_'+Date.now()+'_'+(++seq);const timer=setTimeout(()=>{delete window[id];reject(Error('执行超时，请刷新状态'))},25000);window[id]=(rc,out,err)=>{clearTimeout(timer);delete window[id];Number(rc)===0?resolve(String(out||'').trim()):reject(Error(String(out||err||'执行失败').trim().slice(0,140)))};try{window.ksu.exec(arg,'{}',id)}catch(e){clearTimeout(timer);delete window[id];reject(Error('Root 命令接口调用失败'))}});
}
function show(t){$('msg').textContent=t||''}
function controls(){
 // Let users choose a preset immediately, even while the first status query is
 // still warming up. The backend remains the authority and validates the mode.
 document.querySelectorAll('[data-hz]').forEach(b=>{const v='1280x2800-'+b.dataset.hz;b.disabled=busy||state==='offline'||state==='paused';b.setAttribute('aria-pressed',String(choice===v));});
 $('reload').disabled=busy||state!=='ready';$('reload').classList.toggle('pending',valid(choice)&&choice!==active);$('reloadIcon').textContent=valid(choice)&&choice!==active?'↻':'⟳';$('reloadLabel').textContent=state!=='ready'?'等待就绪':valid(choice)&&choice!==active?'应用':'刷新';
 $('pause').disabled=busy||!state||state==='starting';
 $('ltpoToggle').disabled=busy||state!=='ready';$('ltpoToggle').textContent=ltpoEnabled?'关闭 LTPO 管理':'启用 LTPO 管理';$('ltpoToggle').classList.toggle('enabled',ltpoEnabled);
}
function draw(){controls()}
async function read(){
 const raw=await run('status'),lines=raw.split(/\r?\n/);const field=k=>(lines.find(x=>x.startsWith(k+'='))||'').slice(k.length+1);
 state=field('state');active=field('activeMode');target=field('target');ltpoEnabled=field('ltpo')==='enabled';modes=[...new Set(lines.filter(x=>x.startsWith('mode=')).map(x=>x.slice(5)).filter(valid))];
 if(!valid(choice) || choice===active){if(valid(active))choice=active;else if(valid(target))choice=target;}
 $('state').textContent=({ready:'驱动已就绪',paused:'开机加载已暂停',offline:'驱动未加载',starting:'启动保护中'})[state]||'状态未知';$('hz').textContent=valid(active)?active.split('-')[1]:'—';$('res').textContent=valid(active)?'1280 × 2800':'正在读取活动模式';$('target').textContent='120 Hz';
 const sw=field('phy_switches'),errors=field('phy_failures'),rate=field('dsi_rate'),hop=field('dsi_hopping');const bad=Number(errors)>0,linkOk=Number(sw)>0&&Number(rate)>1168&&hop==='1'&&errors==='0';$('link').textContent=bad?'检测到链路失败':linkOk?'驱动链路检查通过':'驱动链路状态待确认';$('link').className=bad?'bad':linkOk?'good':'';$('values').textContent='DSI '+(rate||'—')+' · 切换 '+(sw||'—')+' · 失败 '+(errors||'—');$('note').textContent=field('result')||(state==='paused'?field('detail'):state==='ready'&&target!==active?'当前活动模式与目标不同':'');$('ltpoState').textContent=ltpoEnabled?'已启用':'未启用';$('ltpoNote').textContent=field('ltpo_detail')|| (ltpoEnabled?'已启用自适应刷新策略管理；请留意功耗与温度。':'建议先保持关闭，确认刷新率切换稳定后再启用。');draw();
}
async function task(arg){if(busy)return;busy=true;draw();show(arg==='status'?'正在刷新状态…':'正在应用 '+(choice.split('-')[1]||'')+'Hz…');try{const out=arg==='status'?'':await run(arg);await new Promise(r=>setTimeout(r,350));await read();show(out||(arg==='status'?'状态已刷新':arg.startsWith('set ')?'已发送切换请求，请以当前活动刷新率为准':'操作完成'));}catch(e){try{await read()}catch(_){}show(e.message)}finally{busy=false;draw()}}
document.querySelectorAll('[data-hz]').forEach(b=>b.addEventListener('click',()=>{choice='1280x2800-'+b.dataset.hz;show('已选 '+b.dataset.hz+'Hz · 点击右上角圆形按钮应用');draw()}));
$('reload').onclick=()=>{if(valid(choice)&&choice!==active)task('set '+choice);else task('status')};
$('ltpoToggle').onclick=()=>{const next=ltpoEnabled?'ltpo-disable':'ltpo-enable';$('dialogTitle').textContent=ltpoEnabled?'关闭无损禁用LTPO？':'启用无损禁用LTPO？';$('dialogText').textContent=ltpoEnabled?'将停止LTPO策略管理，并尽可能恢复启用前保存的属性、设置和驱动节点。':'将关闭部分自适应刷新策略，并随当前刷新率同步下限。可能增加功耗、发热；建议先确认基础刷新率切换稳定。';$('dialog').showModal();$('confirmDialog').onclick=()=>{$('dialog').close();task(next)}};
$('pause').onclick=()=>{const next=state==='paused'?'resume':'pause';$('dialogTitle').textContent=next==='pause'?'暂停开机加载？':'恢复开机加载？';$('dialogText').textContent=next==='pause'?'暂停后重启将不再加载本模块驱动。':'确认设备已稳定且保留救援方案后再恢复。';$('dialog').showModal();$('confirmDialog').onclick=()=>{$('dialog').close();task(next)}};
$('cancelDialog').onclick=()=>$('dialog').close();
// KowSU may report 'starting' or an incomplete mode list on the first WebUI
// launch immediately after boot. Retry status in-place instead of requiring
// the user to close and reopen the WebUI.
let autoPoll=null;
async function pollUntilReady(){
 if(busy)return;
 try{await read();if(state==='ready'){if(autoPoll){clearInterval(autoPoll);autoPoll=null;}show('模块已就绪 · 可选择档位');}else{show(state==='starting'?'显示服务初始化中，正在自动检查…':'正在等待模块就绪…');}}
 catch(e){show('正在重新读取模块状态…');}
}
task('status').then(()=>{if(state!=='ready'&& !autoPoll)autoPoll=setInterval(pollUntilReady,1800);});
setTimeout(()=>{if(state!=='ready'&&!autoPoll)autoPoll=setInterval(pollUntilReady,1800);},2200);
