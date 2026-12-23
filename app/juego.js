/* GachaBirds · app propia
   La interfaz es la misma que la del juego original (aves/index.html); lo que cambia
   es que la partida vive en Supabase y todas las reglas las comprueba el servidor
   (ver supabase/01_esquema.sql). */
{
const $=i=>document.getElementById(i);
const esc=s=>String(s??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const num=n=>Number(n||0).toLocaleString('es-ES');
const CFG=window.GACHABIRDS_CONFIG||{};
let sb=null,D,J,RZ={},PTS={},BASE=[],CUSTOM=[],yo=null,uid=null,ready=false,prueba=false,desfase=0;
let jugadores=[],duelos=[],cambios=[],nombres={},tabAct='sobres',filtro=null,soloMias=false,expSel='',juegos={},premiosHoy=0;

/* ---------- mensajes de error del servidor ---------- */
const ERR={sin_sesion:'Tienes que entrar con tu cuenta.',diario_ya_abierto:'Ya has abierto el sobre de hoy.',sin_sobres_premio:'No te quedan sobres de premio.',
  alias_corto:'Escribe al menos 2 letras.',alias_largo:'Máximo 20 caracteres.',alias_ocupado:'Ese nombre ya lo tiene otro jugador.',
  juego_cerrado:'El juego no está abierto ahora.',ya_respondido:'Ya has respondido a este juego hoy.',mano_invalida:'El equipo tiene que tener 5 aves distintas que tengas.',
  demasiados_duelos_abiertos:'Ya tienes 3 duelos esperando rival.',duelo_no_libre:'Ese duelo ya no está libre.',duelo_propio:'No puedes aceptar tu propio duelo.',
  ya_elegida:'Ya has elegido carta en esta ronda.',carta_usada:'Esa carta ya la has usado.',no_has_ganado:'Este premio no es tuyo.',ya_cobrado:'Ya has cobrado este premio.',
  limite_premios:'Hoy ya has cobrado todos los premios de duelo.',no_repetida:'Necesitas esa carta repetida.',misma_rareza:'Tiene que ser de la misma rareza.',
  cambio_no_disponible:'Ese cambio ya no está disponible.',cambio_propio:'No puedes aceptar tu propio cambio.',sin_monedas:'No tienes repucoins suficientes.',ya_comprada:'Ya has comprado esa carta hoy.',no_esta_en_tienda:'Esa carta ya no está en la tienda.',aun_quedan_premios:'Aún te quedan premios de duelo hoy.',falta_nombre:'Escribe un nombre.',equipo_vacio:'Ese equipo está vacío.',solo_admin:'Solo lo puede hacer el administrador.'};
const msgErr=(e,def)=>{const m=String(e?.message||e||'');if(/Could not find the function|schema cache|does not exist/i.test(m))return 'Falta actualizar el servidor: pega otra vez supabase/instalar.sql en Supabase.';const k=Object.keys(ERR).find(k=>m.includes(k));return k?ERR[k]:def||'Algo ha fallado. Inténtalo de nuevo.'};
async function rpc(fn,args){const {data,error}=await sb.rpc(fn,args||{});if(error)throw error;return data}

/* ---------- tiempo (hora del servidor, en hora española) ---------- */
function ahora(){const p=new Intl.DateTimeFormat('en-CA',{timeZone:J.zona_horaria,year:'numeric',month:'2-digit',day:'2-digit',hour:'2-digit',minute:'2-digit',second:'2-digit',hourCycle:'h23'}).formatToParts(new Date(Date.now()+desfase));const g=t=>p.find(x=>x.type===t).value;return{fecha:`${g('year')}-${g('month')}-${g('day')}`,min:+g('hour')*60+ +g('minute'),seg:+g('second')}}
const hm=m=>String(Math.floor(m/60)%24).padStart(2,'0')+':'+String(m%60).padStart(2,'0');

/* ---------- cartas ---------- */
const C=id=>BASE.find(c=>c.id===id)||CUSTOM.find(c=>c.id===id);
function foto(c){
  const ok=c.img&&((/^[\w\-./]+$/.test(c.img)&&!c.img.includes('..'))||/^https:\/\/[^\s"'<>]+$/.test(c.img));
  return ok?`<img src="${esc(c.img)}" alt="${esc(c.nombre)}" loading="lazy">`:`<div style="display:grid;place-items:center;height:100%;font:700 2em Fraunces,serif;color:#fff">?</div>`;
}
function cardHTML(c,o={}){
  const r=RZ[c.rareza]||RZ.personalizada,p=PTS[c.rareza];
  return `<div class="cw"><div class="card r-${esc(c.rareza)}${o.miss?' miss':''}" style="--c:${r.color}" data-id="${esc(c.id)}" ${o.tab?'tabindex="0"':''} aria-label="${esc(c.nombre)}, ${esc(r.nombre)}">
<div class="win">${o.miss?'':foto(c)}${c.foto&&!o.miss?`<small class="cr">📷 ${esc(c.foto.autor)} · ${esc(c.foto.licencia)}</small>`:''}</div>${p&&!o.miss?`<span class="pt" title="Puntos">${p} pt</span>`:''}<span class="rz">${esc(r.nombre)}</span>${o.qty>1?`<span class="qt">x${o.qty}</span>`:''}
<div class="nm"><b>${esc(o.miss?'???':c.nombre)}</b><i>${esc(o.miss?c.id:c.pendiente?'En preparación':c.cientifico)}</i></div></div></div>`;
}
/* Puntos de cada rareza: fijos si cartas.json los trae en juego.puntos; si no, según lo difícil que es que salga en el sobre diario (igual que el servidor) */
function calcPts(){
  if(J.puntos){Object.assign(PTS,J.puntos);return}
  const pr=J.sobre.prob,n=r=>BASE.filter(c=>c.rareza===r).length,pc=r=>(pr[r]||0)/Math.max(1,n(r));
  for(const r of D.rarezas)PTS[r.id]=pc(r.id)>0?Math.max(1,Math.round(pc('comun')/pc(r.id))):0;
}
const owned=()=>yo?.owned||{};
/* buscador de cartas: por nombre o nombre científico, sin importar tildes, mayúsculas ni el orden de las palabras */
const plano=t=>String(t||'').normalize('NFD').replace(/[\u0300-\u036f]/g,'').toLowerCase();
function coincide(c,q){const t=plano(c.nombre+' '+(c.cientifico||''));return plano(q).split(/\s+/).every(p=>t.includes(p))}
const sinResultados=(q,extra='')=>`<p class="muted nada">No tienes ninguna carta que coincida con «${esc(limpio(q))}»${extra}.</p>`;

/* ---------- cuenta ---------- */
async function arrancar(){
  if(!CFG.url||!CFG.anonKey||!window.supabase){$('save').textContent='Falta configurar el servidor';puerta('config');return}
  sb=window.supabase.createClient(CFG.url,CFG.anonKey,{auth:{persistSession:true,autoRefreshToken:true}});
  let {data:{session}}=await sb.auth.getSession();
  if(session){
    /* si la cuenta guardada en este navegador ya no existe en el servidor (por ejemplo, tras borrar los datos), se olvida */
    const {data:ud,error:ue}=await sb.auth.getUser();
    if(!ud?.user&&ue&&ue.status&&ue.status<500){await sb.auth.signOut({scope:'local'}).catch(()=>{});localStorage.clear();session=null}
  }
  sb.auth.onAuthStateChange((ev,s)=>{if(ev==='SIGNED_OUT'){location.reload()}else if(ev==='SIGNED_IN'&&s&&s.user.id!==uid){entrar(s)}});
  if(session)entrar(session);else{ready=true;renderAll();puerta('login')}
}
async function entrar(session){
  uid=session.user.id;cerrarPuerta();$('save').textContent='Cargando tu partida…';
  try{
    await refrescar();
    await Promise.all([cargarJugadores(),cargarCustom(),cargarDuelos(),cargarCambios()]);
    escuchar();ready=true;$('save').textContent='Partida guardada en tu cuenta';
    renderAll();if(!yo.alias)puerta('nombre');
  }catch(e){console.error(e);$('save').textContent='No se ha podido conectar con el servidor';ready=true;renderAll();puerta('error')}
}
async function refrescar(){
  yo=await rpc('mi_estado');desfase=yo.ahora_ms-Date.now();
  if(yo.puntos_rareza)Object.assign(PTS,yo.puntos_rareza);
  renderMe();
}
async function cargarJugadores(){const {data}=await sb.rpc('lista_jugadores');jugadores=data||[];for(const j of jugadores)nombres[j.id]=j.alias||''}
async function cargarCustom(){const {data}=await sb.from('personalizadas').select('*');CUSTOM=(data||[]).map(p=>({...(p.datos||{}),id:p.id,nombre:p.nombre,dueno:p.dueno,pendiente:p.pendiente,rareza:'personalizada'}))}
async function cargarDuelos(){const {data}=await sb.from('duelos').select('id,estado,a,b,bot,invitado,premio,cats,rondas,ganador,cobrado_en,creado,actualizado').order('creado',{ascending:false}).limit(60);duelos=data||[]}
async function cargarCambios(){const {data}=await sb.from('cambios').select('*').order('creado',{ascending:false}).limit(100);cambios=data||[]}
let rtTimer=null;
function escuchar(){
  /* avisos en tiempo real: si cambia un duelo o un cambio, se recarga la lista */
  const recargar=async t=>{clearTimeout(rtTimer);rtTimer=setTimeout(async()=>{
    if(t==='duelos'){await cargarDuelos();if(duActual)verDuelo();else if(tabAct==='duelos')renderDuelos()}
    else{await Promise.all([cargarCambios(),refrescar()]);if(tabAct==='cambios')renderCambios()}
    const nuevos=[...duelos.flatMap(d=>[d.a,d.b]),...cambios.map(x=>x.de)].filter(i=>i&&!(i in nombres));if(nuevos.length)cargarJugadores();
  },300)};
  sb.channel('gachabirds').on('postgres_changes',{event:'*',schema:'public',table:'duelos'},()=>recargar('duelos'))
    .on('postgres_changes',{event:'*',schema:'public',table:'cambios'},()=>recargar('cambios')).subscribe();
}
const limpio=v=>String(v||'').replace(/\s+/g,' ').trim();
function puerta(modo){
  const g=$('gate'),b=$('gatein');g.classList.add('on');document.body.style.overflow='hidden';
  if(modo==='config'){b.innerHTML=`<img src="img/EU-060.jpg" alt=""><h2 id="gt" style="margin-top:12px">GachaBirds</h2><p>Falta conectar la app con su servidor.</p><p class="small muted">Rellena la URL y la clave pública de Supabase (mira APP.md en el repositorio).</p>`;return}
  if(modo==='error'){b.innerHTML=`<img src="img/EU-060.jpg" alt=""><h2 id="gt" style="margin-top:12px">No se ha podido cargar tu partida</h2><p class="muted">Puede que no haya conexión o que tu cuenta ya no exista. Prueba otra vez o entra de nuevo.</p><div class="row" style="justify-content:center"><button class="pri" id="reint">Reintentar</button><button id="relog">Entrar con otra cuenta</button></div>`;
    $('reint').onclick=()=>location.reload();$('relog').onclick=async()=>{await sb.auth.signOut({scope:'local'}).catch(()=>{});localStorage.clear();location.reload()};return}
  if(modo==='login'){
    b.innerHTML=`<img src="img/EU-060.jpg" alt=""><h2 id="gt" style="margin-top:12px">GachaBirds</h2><p class="muted">Entra con tu cuenta para guardar tu pajarera y jugar contra los demás.</p>
<form id="lf"><input id="em" type="email" autocomplete="email" placeholder="Tu correo" aria-label="Correo" required><input id="pw" type="password" autocomplete="current-password" placeholder="Contraseña (mínimo 6)" aria-label="Contraseña" minlength="6" required>
<p class="small" id="lerr" style="color:#b3261e;min-height:1.4em"></p><div class="row" style="justify-content:center"><button class="pri" id="lin" type="submit">Entrar</button><button id="lup" type="button">Crear cuenta</button></div></form>`;
    const go=async alta=>{
      const em=$('em').value.trim(),pw=$('pw').value,err=$('lerr');
      if(!em||pw.length<6)return err.textContent='Escribe tu correo y una contraseña de al menos 6 caracteres.';
      $('lin').disabled=$('lup').disabled=true;err.textContent='';
      const {data,error}=alta?await sb.auth.signUp({email:em,password:pw}):await sb.auth.signInWithPassword({email:em,password:pw});
      $('lin').disabled=$('lup').disabled=false;
      if(error){err.textContent=/invalid login/i.test(error.message)?'Correo o contraseña incorrectos.':/already registered/i.test(error.message)?'Ese correo ya tiene cuenta. Pulsa Entrar.':error.message;return}
      if(alta&&!data.session){err.style.color='';err.textContent='Te hemos enviado un correo para confirmar la cuenta.';return}
      if(data.session)entrar(data.session);
    };
    $('lf').onsubmit=e=>{e.preventDefault();go(false)};$('lup').onclick=()=>go(true);$('em').focus();return;
  }
  const cambiar=!!yo?.alias;
  b.innerHTML=`<img src="img/EU-053.jpg" alt=""><h2 id="gt" style="margin-top:12px">${cambiar?'Cambia tu nombre':'¡Bienvenido!'}</h2><p class="muted">Elige el nombre con el que te verán los demás en el top, los duelos y los cambios.</p><input id="alias" maxlength="20" autocomplete="off" value="${esc(yo?.alias||'')}" aria-label="Tu nombre de jugador"><p class="small" id="aliasErr" style="color:#b3261e;min-height:1.4em"></p><div class="row" style="justify-content:center"><button class="pri" id="aliasOk">${cambiar?'Guardar':'Empezar a jugar'}</button>${cambiar?'<button id="aliasNo">Cancelar</button>':''}</div>`;
  const inp=$('alias');inp.focus();inp.onkeydown=e=>{if(e.key==='Enter')guardarAlias()};
  $('aliasOk').onclick=guardarAlias;if($('aliasNo'))$('aliasNo').onclick=cerrarPuerta;
}
function cerrarPuerta(){$('gate').classList.remove('on');document.body.style.overflow=''}
async function guardarAlias(){
  const v=limpio($('alias').value),err=$('aliasErr');
  if(v.length<2)return err.textContent=ERR.alias_corto;
  if(v.length>20)return err.textContent=ERR.alias_largo;
  $('aliasOk').disabled=true;
  try{yo.alias=await rpc('poner_alias',{nuevo:v});nombres[uid]=yo.alias;cerrarPuerta();renderAll()}
  catch(e){$('aliasOk').disabled=false;err.textContent=msgErr(e)}
}
const nombre=i=>i===uid?'Tú':(limpio(nombres[i])||'Jugador '+String(i).slice(0,4));
const nombreTop=i=>limpio(nombres[i])||'Jugador '+String(i).slice(0,4);

/* ---------- sobres ---------- */
function tirarLocal(prob){const rs=D.rarezas.map(r=>r.id),tot=rs.reduce((a,r)=>a+(prob[r]||0),0);let x=Math.random()*tot;for(const r of rs){x-=prob[r]||0;if(x<0)return r}return rs[0]}
function abrirPrueba(cfg){/* solo modo prueba del admin: no se guarda nada */
  const res=[];for(let i=0;i<cfg.cartas;i++){const r=tirarLocal(cfg.prob),l=BASE.filter(c=>c.rareza===r),c=l[Math.floor(Math.random()*l.length)];{const n=!owned()[c.id]&&!res.some(x=>x.c.id===c.id);res.push({c,nueva:n,pts:n?PTS[c.rareza]:0})}}return res}
const ordenar=res=>{const ord=D.rarezas.map(r=>r.id);return res.sort((a,b)=>ord.indexOf(a.c.rareza)-ord.indexOf(b.c.rareza))};
function oddsHTML(prob){const tot=Object.values(prob).reduce((a,b)=>a+b,0);return `<div class="odds">${D.rarezas.map(r=>`<div style="--c:${r.color}"><span>${esc(r.nombre)}</span><i style="width:${Math.max(2,(prob[r.id]||0)/tot*100)}%"></i><b>${String(+((prob[r.id]||0)/tot*100).toFixed(1)).replace('.',',')}%</b></div>`).join('')}</div>`}
const ZZ=(()=>{const n=18,d=2.4,pts=[];for(let i=0;i<=n;i++)pts.push(`${i*100/n}% ${i%2?d:0}%`);for(let i=n;i>=0;i--)pts.push(`${i*100/n}% ${100-(i%2?d:0)}%`);return `polygon(${pts.join(',')})`})();
document.documentElement.style.setProperty('--zz',ZZ);
function packHTML(id,cls,foto,tit,sub,ok,lbl){return `<button class="pack ${cls}" id="${id}" ${ok?'':'disabled'} aria-label="${esc(lbl)}"><div class="wr"><div class="lg">GachaBirds<small>Aves de Europa · ${esc(sub)}</small></div><div class="ph"><img src="${foto}" alt=""></div><span class="nb">${esc(tit)}</span></div><div class="cut"></div></button>`}
function renderSobres(){
  const s=J.sobre,e=J.sobre_extra,v=J.sobre_duelo,ok=!!yo&&(prueba||!yo.diario_abierto),okE=!!yo&&(yo.extras>0||prueba),okV=!!yo&&(yo.extras_duelo>0||prueba);
  $('t-sobres').innerHTML=`<div class="panels">
<div class="panel"><div class="sob">${packHTML('abrirD','',s.portada,s.nombre,s.cartas+' cartas',ok,'Abrir sobre diario')}<div><h2>${esc(s.nombre)}</h2><p class="muted">${s.cartas} cartas, uno al día. Se recarga a las 00:00, hora española. También puedes comprar sobres en la Tienda.</p>${oddsHTML(s.prob)}
<p class="small muted">Probabilidad por carta. Cada ave nueva suma puntos al top según su rareza (las repetidas no suman): ${D.rarezas.map(r=>`${esc(r.nombre.toLowerCase())} ${PTS[r.id]}`).join(', ')}.</p>
<p class="big">${!yo?'Cargando…':ok?(prueba?'Toca el sobre (modo prueba)':'¡Toca el sobre para abrirlo!'):'Ya lo has abierto hoy'}</p></div></div></div>
<div class="panel"><div class="sob">${packHTML('abrirE','oro',e.portada,e.nombre,e.cartas+' cartas',okE,'Abrir sobre de premio')}<div><h2>${esc(e.nombre)}</h2><p class="muted">${e.cartas} cartas. Se gana acertando los dos juegos del día.</p>${oddsHTML(e.prob)}
<p class="big">Tienes ${yo?.extras||0}</p></div></div></div>
<div class="panel"><div class="sob">${packHTML('abrirV','duelo',v.portada,v.nombre,v.cartas+' cartas',okV,'Abrir sobre de duelo')}<div><h2>${esc(v.nombre)}</h2><p class="muted">${v.cartas} cartas. Se puede elegir como premio en tus ${J.duelos.premios_por_dia} primeras victorias en duelos de cada día.</p>${oddsHTML(v.prob)}
<p class="big">Tienes ${yo?.extras_duelo||0}</p></div></div></div>
${yo?.es_admin?`<div class="panel"><h2>Modo prueba</h2><p class="muted small">Solo lo ves tú, como administrador. Con el modo prueba abres sobres y juegas a los juegos del día cuando quieras, y no se guarda nada.</p><button id="prueba" aria-pressed="${prueba}">${prueba?'Modo prueba activado':'Activar modo prueba'}</button></div>`:''}
</div>`;
  const rasgar=(btn,fn)=>{btn.classList.add('tear');btn.disabled=true;setTimeout(fn,matchMedia('(prefers-reduced-motion:reduce)').matches?0:750)};
  const abrirSrv=async(tipo,cfg,btn)=>{
    if(prueba){const res=ordenar(abrirPrueba(cfg));rasgar(btn,()=>mostrar(cfg.nombre,res));return}
    btn.disabled=true;
    try{const r=await rpc('abrir_sobre',{tipo});const res=ordenar(r.cartas.map(x=>({c:C(x.id),nueva:x.nueva,pts:x.puntos})));
      rasgar(btn,()=>mostrar(cfg.nombre,res));refrescar()}
    catch(e){btn.disabled=false;alertaEn('t-sobres',msgErr(e));refrescar().then(renderSobres)}
  };
  if($('abrirD'))$('abrirD').onclick=()=>abrirSrv('diario',s,$('abrirD'));
  if($('abrirE'))$('abrirE').onclick=()=>abrirSrv('extra',e,$('abrirE'));
  if($('abrirV'))$('abrirV').onclick=()=>abrirSrv('duelo',v,$('abrirV'));
  if($('prueba'))$('prueba').onclick=()=>{prueba=!prueba;juegos={};renderAll()};
}
function mostrar(tit,res){
  const tot=res.reduce((a,x)=>a+x.pts,0);
  $('ovin').innerHTML=`<h2>${esc(tit)}</h2><p>Toca cada carta para darle la vuelta</p><div class="deal">${res.map(({c,nueva,pts},i)=>`<button class="flip" data-i="${i}" aria-label="Carta ${i+1}, boca abajo"><div><div class="bk">Gacha<br>Birds</div><div class="fr">${cardHTML(c)}</div></div><span class="pts">${nueva?`¡Nueva! +${pts} pt`:'Repetida'}</span></button>`).join('')}</div>
<p id="sum" style="margin-top:30px" hidden>Has sumado <b>${tot} puntos</b>${prueba?' (modo prueba, no se guardan)':''}.</p><div class="row" style="justify-content:center;margin-top:10px"><button id="todas">Ver todas</button><button id="cerrar">Cerrar</button></div>`;
  $('ov').classList.add('on');document.body.style.overflow='hidden';
  const fs=[...$('ovin').querySelectorAll('.flip')];
  const chk=()=>{if(fs.every(f=>f.classList.contains('up')))$('sum').hidden=false};
  fs.forEach(f=>f.onclick=()=>{f.classList.add('up');f.setAttribute('aria-label',res[f.dataset.i].c.nombre);chk()});
  $('todas').onclick=()=>{fs.forEach(f=>f.classList.add('up'));chk()};
  $('cerrar').onclick=cerrar;fs[0]?.focus();
}
function cerrar(){$('ov').classList.remove('on');document.body.style.overflow='';renderAll()}

/* ---------- pajarera ---------- */
function misCustom(){return CUSTOM.filter(c=>c.dueno===uid)}
const listas=()=>misCustom().filter(c=>!c.pendiente);
/* orden de la Pajarera: alfabético, por rareza (de la más rara a la más común) o por fecha (las últimas conseguidas primero) */
let orden=(()=>{try{return localStorage.getItem('gb-orden')||'alfa'}catch(e){return 'alfa'}})();
function ordenCol(a,b){
  const alfa=a.nombre.localeCompare(b.nombre,'es');
  if(orden==='rareza'){const o=D.rarezas.map(r=>r.id);return o.indexOf(b.rareza)-o.indexOf(a.rareza)||alfa}
  if(orden==='fecha'){const f=yo?.adquiridas||{},fa=f[a.id]||0,fb=f[b.id]||0;return fb-fa||alfa}
  return alfa;
}
function renderCol(){
  const own=owned(),EXP=D.expansiones||[],VIS=BASE.filter(c=>!expSel||c.set===expSel),n=VIS.filter(c=>own[c.id]).length;
  $('expbar').innerHTML=`<span class="small muted" style="font-weight:800">Expansiones:</span><button aria-pressed="${!expSel}" data-e="">Todas</button>`+EXP.map(e=>`<button aria-pressed="${expSel===e.id}" data-e="${esc(e.id)}">${esc(e.nombre)} (${BASE.filter(c=>c.set===e.id&&own[c.id]).length}/${BASE.filter(c=>c.set===e.id).length})</button>`).join('');
  $('expbar').querySelectorAll('button[data-e]').forEach(b=>b.onclick=()=>{expSel=b.dataset.e;renderCol()});
  const cnt=r=>VIS.filter(c=>c.rareza===r).length;
  $('bar').innerHTML=`<button aria-pressed="${!filtro}" data-r="">Todas (${n}/${VIS.length})</button>`+D.rarezas.map(r=>`<button class="chip" style="--c:${r.color}" aria-pressed="${filtro===r.id}" data-r="${r.id}"><i></i>${esc(r.nombre)} (${VIS.filter(c=>c.rareza===r.id&&own[c.id]).length}/${cnt(r.id)})</button>`).join('')+
  `<button aria-pressed="${soloMias}" id="solo">Solo las que tengo</button><label class="orden">Ordenar <select id="orden"><option value="alfa" ${orden==='alfa'?'selected':''}>Alfabéticamente</option><option value="rareza" ${orden==='rareza'?'selected':''}>Por rareza</option><option value="fecha" ${orden==='fecha'?'selected':''}>Por fecha de adquisición</option></select></label>`;
  $('bar').querySelectorAll('button[data-r]').forEach(b=>b.onclick=()=>{filtro=b.dataset.r||null;renderCol()});
  $('solo').onclick=()=>{soloMias=!soloMias;renderCol()};
  $('orden').onchange=e=>{orden=e.target.value;try{localStorage.setItem('gb-orden',orden)}catch(x){}renderCol()};
  pintarCol();
}
/* solo la cuadrícula, para no perder el cursor mientras se escribe en el buscador; al buscar no salen las que faltan (su nombre es secreto) */
function pintarCol(){
  const own=owned(),q=$('buscaCol').value.trim();
  let l=[...(expSel?[]:misCustom()),...BASE.filter(c=>(!expSel||c.set===expSel)&&(!filtro||c.rareza===filtro)&&(!(soloMias||q)||own[c.id])).sort(ordenCol)];
  if(q)l=l.filter(c=>coincide(c,q));
  $('grid').innerHTML=q&&!l.length?sinResultados(q,expSel||filtro?' con los filtros elegidos':''):l.map(c=>{const has=c.rareza==='personalizada'||own[c.id];return cardHTML(c,{miss:!has,qty:own[c.id],tab:has})}).join('');
  $('grid').querySelectorAll('.card:not(.miss)').forEach(el=>{el.onclick=()=>zoom(el.dataset.id);el.onkeydown=e=>{if(e.key==='Enter'||e.key===' '){e.preventDefault();zoom(el.dataset.id)}}});
}
$('buscaCol').oninput=pintarCol;
$('buscaCol').onkeydown=e=>{if(e.key==='Enter')e.target.blur()};
function zoom(id){
  const c=C(id),r=RZ[c.rareza];
  const cred=(o,txt)=>o?`${esc(o.autor)}, ${esc(o.licencia)}${/^https:\/\//.test(o.fuente||'')?`, <a href="${esc(o.fuente)}" target="_blank" rel="noopener">${txt}</a>`:''}`:'';
  $('ovin').innerHTML=`<div class="det"><div>${cardHTML(c)}</div><div><h2 style="color:var(--ink);font-size:26px">${esc(c.nombre)}</h2><p style="margin:2px 0 0;color:var(--mute)"><i>${esc(c.cientifico)}</i>${c.nombre_en?' · '+esc(c.nombre_en):''}</p>
<dl><dt>Rareza</dt><dd>${esc(r.nombre)}</dd><dt>Puntos</dt><dd>${PTS[c.rareza]||0}</dd>
${owned()[c.id]?`<dt>Tienes</dt><dd>${owned()[c.id]}</dd>`:''}
${c.foto?`<dt>Foto</dt><dd>${cred(c.foto,'iNaturalist')}</dd>`:''}</dl>
<p class="small muted">¿Cuánto mide, cuánto pesa, cuántas citas tiene? Eso tendrás que saberlo tú para ganar los duelos.</p><button id="cl">Cerrar</button></div></div>`;
  $('ov').classList.add('on');document.body.style.overflow='hidden';$('cl').focus();$('cl').onclick=cerrar;
}

/* ---------- juegos del día (los genera y corrige el servidor) ---------- */
const TIPOS={silueta:{nombre:'¿De quién es la silueta?'},canto:{nombre:'¿De quién es el canto?'}};
/* minutos desde las 00:00 del día en que abre el juego (puede pasar de 24 h, porque cierra al día siguiente) y estado que le toca ahora */
const minJuego=g=>{const v=ahora();return v.min+Math.round((Date.parse(v.fecha)-Date.parse(g.fecha))/864e5)*1440};
const estadoJuego=g=>{const m=minJuego(g);return m<g.ini?'antes':m<g.fin?'abierto':'cerrado'};
async function cargarJuegos(){
  try{const [s,c]=await Promise.all([rpc('juego_hoy',{tipo:'silueta',prueba}),rpc('juego_hoy',{tipo:'canto',prueba})]);juegos={silueta:s,canto:c,t:Date.now()}}
  catch(e){juegos={error:msgErr(e)}}
  if(tabAct==='juegos')renderJuegos();
}
function renderJuegos(){
  if(!yo){$('t-juegos').innerHTML='<p>Cargando…</p>';return}
  if(!juegos.t&&!juegos.error){$('t-juegos').innerHTML='<p>Cargando…</p>';cargarJuegos();return}
  if(juegos.error){$('t-juegos').innerHTML=`<div class="msg err">${esc(juegos.error)}</div>`;return}
  const g=juegos.silueta;
  const head=`<p class="muted">Cada día a las <b>${hm(g.ini)}</b> (hora española) se abren dos juegos nuevos, y puedes jugar ${g.ini===0&&g.fin===1440?'durante todo el día':`hasta las <b>${hm(g.fin)}</b>${g.fin>1440?' del día siguiente':''}`}. Tienes un intento en cada uno. Si aciertas los dos, ganas un sobre de premio de ${J.sobre_extra.cartas} cartas.</p>`;
  $('t-juegos').innerHTML=head+`<div class="panels">${Object.keys(TIPOS).map(t=>panelJuego(juegos[t])).join('')}</div>`;
  $('t-juegos').querySelectorAll('.opts button[data-c]').forEach(b=>b.onclick=()=>responder(b.dataset.t,b.dataset.c));
}
function panelJuego(g){
  const tipo=g.tipo,hecho=g.respuesta;let body='';
  if(g.estado==='antes'&&!hecho){const falta=g.ini-minJuego(g);body=`<p class="big">Empieza a las ${hm(g.ini)}</p><p class="muted">Faltan ${falta>=60?Math.floor(falta/60)+' h ':''}${Math.max(0,falta%60)} min.</p>`}
  else{
    const sol=g.solucion&&C(g.solucion),ver=!!hecho||g.estado==='cerrado';
    const medio=tipo==='silueta'?`<div class="sil"><img src="${esc(g.media)}" alt="Silueta del ave del día"></div>`:`<audio controls preload="none" src="${esc(g.media)}"></audio>`;
    const btn=o=>{let cl='';if(sol&&o.id===sol.id&&(g.estado==='cerrado'||hecho?.ok))cl='ok';if(hecho&&hecho.elegida===o.id)cl=hecho.ok?'ok':'ko';
      return `<button data-t="${tipo}" ${ver?'disabled':`data-c="${esc(o.id)}"`} class="${cl}">${esc(o.nombre)}</button>`};
    let res='';
    if(hecho)res=`<div class="msg${hecho.ok?'':' err'}">${hecho.ok?'¡Correcto! '+premioTxt(tipo):'No es esa.'+(g.estado==='cerrado'?'':' La solución se verá cuando cierre el juego, a las '+hm(g.fin)+'.')}</div>`;
    else if(g.estado==='cerrado')res=`<div class="msg">El juego de hoy ya ha cerrado. Vuelve mañana a las ${hm(g.ini)}.</div>`;
    const cred=sol&&(hecho?.ok||g.estado==='cerrado')?`<p class="small muted">Era ${esc(sol.nombre)} (<i>${esc(sol.cientifico)}</i>).${tipo==='canto'?` Grabación: ${esc(sol.canto.autor)}, ${esc(sol.canto.licencia)}, xeno-canto ${esc(sol.canto.xc)}.`:' Silueta sacada de la foto de '+esc(sol.foto.autor)+'.'}</p>`:'';
    body=medio+`<div class="opts">${(g.opciones||[]).map(btn).join('')}</div>`+res+cred;
  }
  const ant=g.anterior,as=ant&&C(ant.solucion);
  if(as)body+=`<p class="small muted">Solución del juego anterior: <b>${esc(as.nombre)}</b>${ant.elegida?ant.ok?' (la acertaste)':` (dijiste ${esc(C(ant.elegida)?.nombre)})`:''}.</p>`;
  return `<div class="panel"><h2>${TIPOS[tipo].nombre}</h2>${body}</div>`;
}
function premioTxt(tipo){const o=juegos[tipo==='silueta'?'canto':'silueta']?.respuesta;
  return !o?'Acierta también el otro juego para ganar el sobre de premio.':o.ok?'Has acertado los dos: ¡ganas un sobre de premio!':'Para el sobre había que acertar los dos.'}
async function responder(tipo,id){
  if(prueba){const ok=id===juegos[tipo].solucion;const m=document.createElement('div');m.className='msg'+(ok?'':' err');m.textContent=(ok?'Correcto':'Incorrecto')+' (modo prueba, no se guarda)';$('t-juegos').prepend(m);setTimeout(()=>m.remove(),2500);return}
  $('t-juegos').querySelectorAll('.opts button').forEach(b=>b.disabled=true);
  /* si ha cerrado con la pantalla abierta, no se gasta el intento del juego nuevo */
  if(estadoJuego(juegos[tipo])!=='abierto'){await cargarJuegos();alertaEn('t-juegos','Ese juego ya ha cerrado. Este es el nuevo.');return}
  try{await rpc('responder_juego',{tipo,carta:id});await refrescar()}
  catch(e){alertaEn('t-juegos',msgErr(e))}
  await cargarJuegos();
}

/* ---------- duelos (el servidor guarda la carta de cada uno en secreto y resuelve la ronda) ---------- */
let duActual=null,duDoc=null,duPoll=null,selec=[],buscaDu='';
const CATS=()=>J.duelos.categorias;
const TM=()=>J.duelos.rondas;  // aves por equipo = rondas del duelo
const catDe=id=>CATS().find(c=>c.id===id)||{id,nombre:id,gana:'mayor'};
const misCartas=()=>[...listas(),...BASE.filter(c=>owned()[c.id])];
async function renderDuelos(){
  const el=$('t-duelos');
  if(!yo){el.innerHTML='<p>Cargando…</p>';return}
  if(duActual)return renderDuelo();
  const abiertos=duelos.filter(d=>d.estado==='abierto'&&d.a!==uid&&(!d.invitado||d.invitado===uid)).sort((x,y)=>(y.invitado===uid)-(x.invitado===uid)),mios=duelos.filter(d=>(d.a===uid||d.b===uid)&&d.estado!=='cancelado').slice(0,12);
  const act=document.activeElement,cursor=act?.id==='buscaDu'?[act.selectionStart,act.selectionEnd]:null;  // si llega un aviso mientras se escribe, no se pierde el cursor
  el.innerHTML=`<p class="muted">Elige ${TM()} de tus cartas. Se juega al mejor de ${TM()} rondas: en cada ronda sale al azar una de las ${CATS().length} categorías (${CATS().map(c=>esc(c.nombre.toLowerCase())).join(', ')}) y los dos elegís a la vez, sin ver la del otro, qué carta sacar. Cada carta se usa una vez. Si no hay nadie con quien jugar, puedes jugar contra el bot, que usa ${TM()} aves del juego, a menudo buenas en alguna categoría, y da los mismos premios. Si al final hay empate, se juega una ronda de desempate con otra categoría y podéis sacar cualquiera de vuestras ${TM()} cartas. Quien gane elige ${J.duelos.puntos_victoria} puntos o un sobre de 1 carta. Cuando ya has cobrado los ${J.duelos.premios_por_dia} premios del día, cada victoria te da ${J.duelos.monedas_victoria} repucoins al momento. Premios de duelo hoy: ${premiosHoy} de ${J.duelos.premios_por_dia}.</p>
<div class="panels"><div class="panel"><h2>Crear un duelo</h2>${revancha?`<div class="msg" style="margin-bottom:10px"><b>${revancha.bot?'Otra partida contra el bot':'Revancha contra '+esc(nombre(revancha.rival))}</b>: elige tus ${TM()} cartas o un equipo y pulsa el botón.<div class="row" style="margin-top:8px"><button class="pri" id="revGo" ${selec.length===TM()?'':'disabled'}>${revancha.bot?'Jugar contra el bot':'Retar a '+esc(nombre(revancha.rival))}</button><button id="revNo">Cancelar</button></div></div>`:''}${misCartas().length<TM()?`<p>Necesitas al menos ${TM()} cartas. Abre tu sobre diario y vuelve cuando las tengas.</p>`:`${equiposHTML()}<div class="row" style="align-items:center;margin-bottom:4px"><button id="azar">🎲 Equipo aleatorio</button><span class="small muted">Elige ${TM()} cartas (${selec.length}/${TM()}).</span></div><input type="search" class="busca" id="buscaDu" value="${esc(buscaDu)}" placeholder="🔍 Buscar entre tus cartas" aria-label="Buscar entre tus cartas" autocomplete="off" enterkeyhint="search"><div class="pick" id="pk"></div><div class="row" style="margin-top:10px"><button class="pri" id="crear" ${selec.length===TM()?'':'disabled'}>Crear duelo</button><button class="pri" id="bot" ${selec.length===TM()?'':'disabled'}>Jugar contra el bot</button></div>`}</div>
<div class="panel"><h2>Duelos abiertos</h2>${abiertos.length?`<table>${abiertos.map(d=>`<tr><td>${d.invitado===uid?'🔁 Revancha de '+esc(nombre(d.a)):esc(nombre(d.a))}</td><td class="n"><button data-unir="${esc(d.id)}" ${selec.length===TM()?'':'disabled'}>Aceptar</button></td></tr>`).join('')}</table><p class="small muted">Para aceptar, elige antes tus ${TM()} cartas a la izquierda.</p>`:'<p class="muted">No hay ninguno. Crea uno y espera a que alguien lo acepte.</p>'}
<h2 style="margin-top:18px">Tus duelos</h2>${mios.length?`<table>${mios.map(d=>`<tr><td>${d.bot?'🤖 Bot':d.b?esc(nombre(d.a===uid?d.b:d.a)):d.invitado?'Revancha: esperando a '+esc(nombre(d.invitado)):'Esperando rival'}</td><td>${d.estado==='fin'?(d.ganador===uid?'Ganado':d.ganador==='empate'?'Empate':'Perdido'):d.estado==='jugando'?'En juego':'Abierto'}</td><td class="n"><button data-ver="${esc(d.id)}">${d.estado==='abierto'?'Ver':'Abrir'}</button></td></tr>`).join('')}</table>`:'<p class="muted">Aún no has jugado ninguno.</p>'}</div></div>`;
  if($('pk')){
    pintarPick();
    const b=$('buscaDu');b.oninput=()=>{buscaDu=b.value;pintarPick()};b.onkeydown=e=>{if(e.key==='Enter')b.blur()};
    if(cursor){b.focus({preventScroll:true});b.setSelectionRange(...cursor)}
  }
  if($('crear'))$('crear').onclick=crearDuelo;
  if($('azar'))$('azar').onclick=()=>{const l=misCartas().slice();for(let i=l.length-1;i>0;i--){const j=Math.floor(Math.random()*(i+1));[l[i],l[j]]=[l[j],l[i]]}selec=l.slice(0,TM()).map(c=>c.id);renderDuelos()};
  if($('revGo'))$('revGo').onclick=()=>volverAJugar(revancha,selec.slice());
  if($('revNo'))$('revNo').onclick=()=>{revancha=null;renderDuelos()};
  el.querySelectorAll('[data-usaeq]').forEach(b=>b.onclick=()=>{const q=(yo.equipos||[])[+b.dataset.usaeq];selec=(q?.cartas||q||[]).slice();renderDuelos()});
  el.querySelectorAll('[data-nomeq]').forEach(x=>{x.onkeydown=e=>{if(e.key==='Enter')x.blur()};x.onchange=()=>renombrarEquipo(+x.dataset.nomeq,x.value)});
  el.querySelectorAll('[data-guardaeq]').forEach(b=>b.onclick=()=>guardarEquipo(+b.dataset.guardaeq,selec.slice()));
  el.querySelectorAll('[data-borraeq]').forEach(b=>b.onclick=()=>guardarEquipo(+b.dataset.borraeq,[]));
  if($('bot'))$('bot').onclick=async()=>{if(selec.length!==TM())return;try{const id=await rpc('crear_duelo_bot',{mano:selec});selec=[];await cargarDuelos();abrirDuelo(id)}catch(e){alertaEn('t-duelos',msgErr(e,'No se ha podido empezar el duelo.'))}};
  el.querySelectorAll('[data-unir]').forEach(b=>b.onclick=()=>unirse(b.dataset.unir));
  el.querySelectorAll('[data-ver]').forEach(b=>b.onclick=()=>abrirDuelo(b.dataset.ver));
}
/* cartas para elegir el equipo, filtradas por el buscador (las ya elegidas siguen elegidas aunque no se vean) */
function pintarPick(){
  const q=buscaDu.trim(),l=misCartas().filter(c=>!q||coincide(c,q));
  $('pk').innerHTML=l.length?l.map(c=>`<div data-s="${esc(c.id)}" class="${selec.includes(c.id)?'sel':''}">${cardHTML(c)}</div>`).join(''):sinResultados(q);
  $('pk').querySelectorAll('[data-s]').forEach(x=>x.onclick=()=>{const id=x.dataset.s;if(selec.includes(id))selec=selec.filter(i=>i!==id);else if(selec.length<TM())selec.push(id);renderDuelos()});
}
/* 3 equipos guardados: cada uno son las aves de un equipo para elegirlas de un toque */
function equiposHTML(){
  const eqs=yo.equipos||[],tengo=id=>misCartas().some(c=>c.id===id);
  return `<div class="equipos"><p class="small" style="margin:0 0 6px;font-weight:800">Tus equipos</p>${[0,1,2].map(i=>{const q=eqs[i],e=q?.cartas||(Array.isArray(q)?q:null),nom=q?.nombre||'Equipo '+(i+1);
    const ok=e&&e.every(tengo),act=e&&selec.length===TM()&&e.every(x=>selec.includes(x));
    return `<div class="eq${act?' act':''}">${e?`<input class="eqn" data-nomeq="${i}" value="${esc(nom)}" maxlength="24" aria-label="Nombre del equipo ${i+1}" title="Toca para cambiar el nombre">`:`<b>${esc(nom)}</b>`}<span class="small">${e?e.map(x=>esc(C(x)?.nombre||x)).join(', ')+(ok?'':' <i class="muted">(ya no tienes alguna)</i>'):'<i class="muted">Vacío</i>'}</span>
<span class="row">${e&&ok?`<button data-usaeq="${i}">Usar</button>`:''}<button data-guardaeq="${i}" ${selec.length===TM()?'':'disabled'} title="Guarda aquí las ${TM()} cartas que tienes elegidas">Guardar elegidas</button>${e?`<button data-borraeq="${i}" aria-label="Borrar ${esc(nom)}">Borrar</button>`:''}</span></div>`}).join('')}<p class="small muted" style="margin:2px 0 0">Elige ${TM()} cartas y pulsa «Guardar elegidas». Toca el nombre de un equipo para cambiarlo.</p></div>`;
}
async function guardarEquipo(i,mano){
  try{yo.equipos=await rpc('guardar_equipo',{hueco:i+1,mano});renderDuelos();alertaEn('t-duelos',mano.length?'Equipo guardado.':'Equipo borrado.',true)}
  catch(e){alertaEn('t-duelos',msgErr(e))}
}
async function renombrarEquipo(i,nombre){
  nombre=limpio(nombre);if(!nombre)return renderDuelos();
  try{yo.equipos=await rpc('renombrar_equipo',{hueco:i+1,nombre});renderDuelos();alertaEn('t-duelos','Nombre guardado.',true)}
  catch(e){alertaEn('t-duelos',msgErr(e));renderDuelos()}
}
/* volver a jugar: contra el bot o revancha contra la misma persona (solo ella puede aceptarla) */
let revancha=null;
async function volverAJugar(r,mano){
  try{
    const id=r.bot?await rpc('crear_duelo_bot',{mano}):await rpc('crear_duelo',{mano,invitado:r.rival});
    revancha=null;selec=[];await cargarDuelos();abrirDuelo(id);
  }catch(e){alertaEn('t-duelos',msgErr(e,'No se ha podido empezar el duelo.'))}
}
async function crearDuelo(){
  if(selec.length!==TM())return;
  try{const id=await rpc('crear_duelo',{mano:selec});selec=[];await cargarDuelos();abrirDuelo(id)}
  catch(e){alertaEn('t-duelos',msgErr(e,'No se ha podido crear el duelo.'))}
}
async function unirse(id){
  if(selec.length!==TM())return;
  try{await rpc('unirse_duelo',{duelo:id,mano:selec});selec=[];await cargarDuelos();abrirDuelo(id)}
  catch(e){alertaEn('t-duelos',msgErr(e,'No se ha podido aceptar el duelo.'));cargarDuelos().then(renderDuelos)}
}
function abrirDuelo(id){cerrarDuelo();duActual=id;duDoc=null;renderDuelo();verDuelo();duPoll=setInterval(verDuelo,3000)}
function cerrarDuelo(){clearInterval(duPoll);duPoll=null;duActual=null;duDoc=null}
async function verDuelo(){
  if(!duActual)return;const id=duActual;
  try{const d=await rpc('ver_duelo',{duelo:id});if(id!==duActual)return;
    const k=JSON.stringify(d);if(k===duDoc?._k)return;duDoc={...d,_k:k};
    if(d.estado==='fin'||d.estado==='cancelado'){clearInterval(duPoll);premiosHoy=await rpc('premios_hoy');refrescar().catch(()=>{})}
    if(tabAct==='duelos')renderDuelo();
  }catch(e){}
}
function rondasDe(d){
  const rs=(d.rondas||[]).map(x=>({...x,cat:catDe(x.cat)}));
  return{rs,wa:rs.filter(x=>x.g===1).length,wb:rs.filter(x=>x.g===2).length};
}
function renderDuelo(){
  const el=$('t-duelos'),d=duDoc;
  if(!d){el.innerHTML='<p>Cargando duelo…</p><button id="vol">Volver</button>';$('vol').onclick=()=>{cerrarDuelo();renderDuelos()};return}
  const yoL=d.a===uid?'a':d.b===uid?'b':null,otro=yoL==='a'?d.b:d.a,rival=d.bot?'el bot':nombre(otro);
  const back='<button id="vol">Volver a duelos</button>';
  const volver=()=>{cerrarDuelo();cargarDuelos().then(renderDuelos)};
  if(d.estado==='abierto'||d.estado==='cancelado'){el.innerHTML=`<div class="panel"><h2>${d.estado==='cancelado'?'Duelo cancelado':'Esperando rival'}</h2><p class="muted">${d.estado==='cancelado'?'Este duelo se canceló.':'Tu duelo está abierto. Cuando alguien lo acepte, empezará aquí.'}</p><div class="hand">${(d.mi_mano||[]).map(i=>C(i)?cardHTML(C(i)):'').join('')}</div><div class="row" style="margin-top:12px">${back}${yoL==='a'&&d.estado==='abierto'?'<button id="canc">Cancelar duelo</button>':''}</div></div>`;
    $('vol').onclick=volver;if($('canc'))$('canc').onclick=async()=>{try{await rpc('cancelar_duelo',{duelo:duActual})}catch(e){}volver()};return}
  const mine=d.mi_mano||[],N=mine.length||TM(),R=rondasDe(d),fin=d.estado==='fin',suyas=[...new Set(R.rs.slice(0,N).map(x=>yoL==='b'?x.ca:x.cb))];
  const yoIdx=yoL==='b'?2:1,r=R.rs.length,desemp=r>=N,usadas=desemp?[]:R.rs.map(x=>yoL==='b'?x.cb:x.ca);
  const marc=`<div class="rounds">${R.rs.map((x,i)=>`<span class="${x.g===0?'':x.g===yoIdx?'w':'l'}">${i>=N?'Desempate':'Ronda '+(i+1)}: ${esc(x.cat.nombre)} · ${x.g===0?'empate':x.g===yoIdx?'ganada':'perdida'}</span>`).join('')}</div>`;
  let cuerpo='';
  if(fin){const g=d.ganador;cuerpo=`<p class="big">${!yoL?'Duelo terminado':g===uid?'¡Has ganado el duelo!':g==='empate'?'Empate':'Has perdido el duelo'}</p>`+premioHTML(d)+(yoL?`<div class="row" style="margin-top:10px" id="otra"><button class="pri" id="otraBtn">🔁 Volver a jugar${d.bot?'':' contra '+esc(rival)}</button></div>`:'')}
  else{
    const cat=catDe(d.cats[r]);
    cuerpo=`<p>${desemp?'<b>Ronda de desempate.</b>':`Ronda ${r+1} de ${N}.`} Categoría: <span class="cat">${esc(cat.nombre)}</span> <span class="muted small">(gana ${cat.gana==='mayor'?'el valor más alto':'el valor más bajo'})</span></p>`;
    if(!yoL)cuerpo+='<p class="muted">Estás viendo un duelo de otros jugadores.</p>';
    else if(d.mi_eleccion)cuerpo+=`<p class="muted">Has elegido ${esc(C(d.mi_eleccion)?.nombre)}. ${d.bot?'El bot está eligiendo…':'Esperando a que tu rival elija…'}</p>`;
    else cuerpo+=`<p>Elige qué carta sacas en esta ronda${desemp?' (puedes usar cualquiera de tus cartas)':''}:${d.rival_eligio?' <b>(tu rival ya ha elegido)</b>':''}</p>`;
  }
  const hand=`<h3 style="margin:16px 0 0">Tus cartas</h3><div class="hand" id="hand">${mine.map(i=>`<div data-j="${esc(i)}" class="${usadas.includes(i)||d.mi_eleccion===i?'used':''}">${C(i)?cardHTML(C(i)):''}</div>`).join('')}</div>
<h3 style="margin:16px 0 0">${d.bot?"Cartas del bot":"Cartas de "+esc(rival)}</h3><p class="small muted" style="margin:2px 0 0">Solo ves las que ya ha jugado.</p><div class="hand">${suyas.map(i=>`<div class="used">${C(i)?cardHTML(C(i)):''}</div>`).join('')}${Array.from({length:Math.max(0,N-suyas.length)},()=>'<div><div class="dorso" aria-label="Carta oculta">Gacha<br>Birds</div></div>').join('')}</div>`;
  const ult=R.rs.length?R.rs[R.rs.length-1]:null;
  const ultHTML=ult?`<p style="margin:14px 0 0"><b>Última ronda (${esc(ult.cat.nombre)}):</b> ${ult.g===0?'empate':ult.g===yoIdx?'¡la has ganado!':'la ha ganado tu rival'}</p><div class="vs"><div>${cardHTML(C(yoL==='b'?ult.cb:ult.ca))}<p>${ult.g===yoIdx?'🏆':''}</p></div><b>vs</b><div>${cardHTML(C(yoL==='b'?ult.ca:ult.cb))}<p>${ult.g&&ult.g!==yoIdx?'🏆':''}</p></div></div>`:'';
  el.innerHTML=`<div class="panel"><h2>Duelo contra ${esc(rival)}</h2>${marc}${cuerpo}${ultHTML}${hand}<div class="row" style="margin-top:14px">${back}</div></div>`;
  $('vol').onclick=volver;
  if(yoL&&!fin&&!d.mi_eleccion)el.querySelectorAll('#hand [data-j]:not(.used)').forEach(x=>{x.style.cursor='pointer';x.onclick=()=>jugar(x.dataset.j)});
  el.querySelectorAll('[data-premio]').forEach(b=>b.onclick=()=>cobrar(b.dataset.premio));
  if($('otraBtn'))$('otraBtn').onclick=()=>{
    const r=d.bot?{bot:true}:{rival:otro},mano=d.mi_mano||[];
    if(mano.length!==TM()){revancha=r;selec=[];cerrarDuelo();renderDuelos();return}  // duelo antiguo de 3 aves: hay que elegir equipo nuevo
    $('otra').innerHTML=`<p style="margin:0;width:100%">¿Con qué cartas?</p><button class="pri" id="otraMismo">Con el mismo equipo</button><button id="otraCambio">Cambiar equipo</button>`;
    $('otraMismo').onclick=()=>volverAJugar(r,mano);
    $('otraCambio').onclick=()=>{revancha=r;selec=[];cerrarDuelo();renderDuelos();$('t-duelos').scrollIntoView({behavior:'smooth'})};
  };
}
async function jugar(cardId){
  try{await rpc('jugar_carta',{duelo:duActual,carta:cardId});duDoc=null;await verDuelo()}
  catch(e){alertaEn('t-duelos',msgErr(e))}
}
function premioHTML(d){
  if(d.ganador!==uid)return'';
  if(d.cobrado_en)return d.premio==='monedas'?`<div class="msg">${RC}<b>+${J.duelos.monedas_victoria} repucoins</b> sumados a tu cuenta (ya tenías los ${J.duelos.premios_por_dia} premios del día).</div>`:'<div class="msg">Ya has cobrado el premio de este duelo.</div>';
  if(premiosHoy>=J.duelos.premios_por_dia)return`<div class="msg">Ya has cobrado tus ${J.duelos.premios_por_dia} premios de duelo de hoy. Los repucoins de esta victoria se suman solos en cuanto termina el duelo.</div>`;
  return `<p>Elige tu premio:</p><div class="row"><button class="pri" data-premio="puntos">${J.duelos.puntos_victoria} puntos</button><button class="pri" data-premio="sobre">Sobre de ${J.sobre_duelo.cartas} cartas</button></div>`;
}
async function cobrar(tipo){
  $('t-duelos').querySelectorAll('[data-premio]').forEach(b=>b.disabled=true);
  try{await rpc('cobrar_premio',{duelo:duActual,tipo});premiosHoy=await rpc('premios_hoy');await refrescar()}
  catch(e){alertaEn('t-duelos',msgErr(e))}
  duDoc=null;await verDuelo();
}

/* ---------- cambios ---------- */
let ofDoy=null,ofPido='';
const dups=()=>BASE.filter(c=>(owned()[c.id]||0)>=2);
function renderCambios(){
  const el=$('t-cambios');
  if(!yo){el.innerHTML='<p>Cargando…</p>';return}
  const own=owned(),d=dups(),abiertos=cambios.filter(x=>x.estado==='abierto'&&x.de!==uid),mios=cambios.filter(x=>x.de===uid&&x.estado!=='cancelado').slice(0,10);
  const doy=ofDoy&&C(ofDoy);
  const mismas=doy?BASE.filter(c=>c.rareza===doy.rareza&&c.id!==doy.id).sort((a,b)=>a.nombre.localeCompare(b.nombre,'es')):[];
  const aceptable=x=>{if(x.pido)return (own[x.pido]||0)>=2;return d.some(c=>c.rareza===x.rareza&&c.id!==x.doy)};
  el.innerHTML=`<p class="muted">Solo se cambian cartas <b>repetidas</b> y de la <b>misma rareza</b>, así ninguno de los dos pierde ni gana puntos. La carta que ofreces se aparta al publicar el cambio y vuelve a tu pajarera si lo cancelas.</p>
<div class="panels"><div class="panel"><h2>Ofrecer un cambio</h2>${d.length?`<p class="small muted">1. Elige la repetida que das:</p><div class="pick" id="pkc">${d.map(c=>`<div data-d="${esc(c.id)}" class="${ofDoy===c.id?'sel':''}">${cardHTML(c,{qty:own[c.id]})}</div>`).join('')}</div>
${doy?`<label style="margin-top:12px">2. Qué pides a cambio (${esc(RZ[doy.rareza].nombre.toLowerCase())})<select id="pido"><option value="">Cualquiera de la misma rareza</option>${mismas.map(c=>`<option value="${esc(c.id)}" ${ofPido===c.id?'selected':''}>${esc(c.nombre)}${own[c.id]?'':' (no la tienes)'}</option>`).join('')}</select></label><div class="row" style="margin-top:10px"><button class="pri" id="pub">Publicar cambio</button></div>`:''}`:'<p class="muted">Aún no tienes cartas repetidas.</p>'}</div>
<div class="panel"><h2>Cambios de otros</h2>${abiertos.length?abiertos.map(x=>{const a=C(x.doy),b=x.pido&&C(x.pido),ok=aceptable(x),mis=d.filter(c=>c.rareza===x.rareza&&c.id!==x.doy);
 return `<div style="border-bottom:2px solid var(--line);padding:10px 0"><p class="small"><b>${esc(nombre(x.de))}</b> da <b>${esc(a?.nombre)}</b> y pide <b>${b?esc(b.nombre):'cualquier '+esc(RZ[x.rareza].nombre.toLowerCase())+' repetida'}</b></p>
 <div class="row">${!x.pido&&ok?`<select data-sel="${esc(x.id)}">${mis.map(c=>`<option value="${esc(c.id)}">Doy: ${esc(c.nombre)}</option>`).join('')}</select>`:''}<button data-ac="${esc(x.id)}" ${ok?'':'disabled'}>${ok?'Aceptar':'No tienes esa repetida'}</button></div></div>`}).join(''):'<p class="muted">No hay cambios abiertos ahora mismo.</p>'}</div>
<div class="panel"><h2>Tus cambios</h2>${mios.length?`<table>${mios.map(x=>`<tr><td>${esc(C(x.doy)?.nombre)} ⇄ ${x.recibe?esc(C(x.recibe)?.nombre):x.pido?esc(C(x.pido)?.nombre):'cualquiera'}</td><td>${x.estado==='abierto'?'Abierto':'Hecho'}</td><td class="n">${x.estado==='abierto'?`<button data-ca="${esc(x.id)}">Cancelar</button>`:''}</td></tr>`).join('')}</table>`:'<p class="muted">No has publicado ninguno.</p>'}</div></div>`;
  el.querySelectorAll('[data-d]').forEach(x=>x.onclick=()=>{ofDoy=ofDoy===x.dataset.d?null:x.dataset.d;ofPido='';renderCambios()});
  if($('pido'))$('pido').onchange=e=>ofPido=e.target.value;
  if($('pub'))$('pub').onclick=()=>accionCambio('publicar_cambio',{doy:ofDoy,pido:ofPido||null},'Cambio publicado.',()=>{ofDoy=null;ofPido=''});
  el.querySelectorAll('[data-ac]').forEach(b=>b.onclick=()=>{const x=cambios.find(c=>c.id===b.dataset.ac);accionCambio('aceptar_cambio',{cambio:b.dataset.ac,doy:el.querySelector(`[data-sel="${b.dataset.ac}"]`)?.value||null},'¡Cambio hecho! Ya tienes '+(C(x?.doy)?.nombre||'la carta')+'.')});
  el.querySelectorAll('[data-ca]').forEach(b=>b.onclick=()=>accionCambio('cancelar_cambio',{cambio:b.dataset.ca},'Cambio cancelado. La carta vuelve a tu pajarera.'));
}
async function accionCambio(fn,args,okTxt,antes){
  if(prueba)return alertaEn('t-cambios','En modo prueba no se hacen cambios.');
  try{await rpc(fn,args);antes?.();await Promise.all([cargarCambios(),refrescar()]);renderCambios();alertaEn('t-cambios',okTxt,true)}
  catch(e){alertaEn('t-cambios',msgErr(e));await cargarCambios();renderCambios()}
}
function alertaEn(sec,t,ok){const m=document.createElement('div');m.className='msg'+(ok?'':' err');m.textContent=t;$(sec).prepend(m);setTimeout(()=>m.remove(),4000)}

/* ---------- tienda (3 cartas al día, iguales para todos; cada uno puede comprar cada carta una vez) ---------- */
let tiendaD=null;
const RC='<img class="rc" src="iconos/repucoin.svg" alt="repucoins">';
const precio=c=>J.tienda.precios[c.rareza]||0,venta=c=>Math.floor(precio(c)*J.tienda.venta);
async function renderTienda(){
  const el=$('t-tienda');
  if(!yo){el.innerHTML='<p>Cargando…</p>';return}
  if(!tiendaD){el.innerHTML='<p>Cargando…</p>';try{tiendaD=await rpc('tienda_hoy')}catch(e){el.innerHTML=`<div class="msg err">${esc(msgErr(e))}</div>`;return}if(tabAct!=='tienda')return}
  const mon=yo.monedas||0,own=owned(),d=dups(),s=J.sobre,e=J.sobre_suelto;
  el.innerHTML=`<p class="muted">Tienes <b class="mon">${RC}${num(mon)} repucoins</b>. Los repucoins se ganan vendiendo cartas repetidas y con las victorias en duelos cuando ya has cobrado los ${J.duelos.premios_por_dia} premios del día.</p>
<div class="panels"><div class="panel" style="grid-column:1/-1"><h2>Cartas de hoy</h2><p class="small muted">Cambian cada día a las 00:00. Son las mismas para todos, y cada uno puede comprar cada carta una vez. Salen con las probabilidades de los sobres, sin ${esc((J.tienda.sin_rarezas||[]).map(r=>RZ[r]?.nombre.toLowerCase()).join(', '))}.</p>
<div class="tgrid">${tiendaD.cartas.map(x=>{const c=C(x.id);return `<div class="tcard">${cardHTML(c,{qty:own[c.id]})}<p class="precio mon">${RC}${num(x.precio)}</p><div class="row"><button class="pri" data-compra="${esc(c.id)}" ${x.comprada||mon<x.precio?'disabled':''}>${x.comprada?'Comprada':'Comprar'}</button></div></div>`}).join('')}</div></div>
<div class="panel"><h2>Sobres</h2><p class="small muted">Se abren al momento. Las cartas suman puntos al top como las de cualquier sobre.</p>
<table><tr><td>${esc(s.nombre)}<br><span class="small muted">${s.cartas} cartas</span></td><td class="n"><button class="pri" data-sobre="diario" ${mon<s.precio?'disabled':''}><span class="mon">${RC}${num(s.precio)}</span></button></td></tr>
<tr><td>${esc(e.nombre)}<br><span class="small muted">${e.cartas} carta</span></td><td class="n"><button class="pri" data-sobre="extra" ${mon<e.precio?'disabled':''}><span class="mon">${RC}${num(e.precio)}</span></button></td></tr></table>
<h2 style="margin-top:18px">Precios</h2><table><tr><th>Rareza</th><th class="n">Comprar</th><th class="n">Vender</th></tr>${D.rarezas.map(r=>`<tr><td>${esc(r.nombre)}</td><td class="n">${(J.tienda.sin_rarezas||[]).includes(r.id)?'—':num(J.tienda.precios[r.id])}</td><td class="n">${num(Math.floor(J.tienda.precios[r.id]*J.tienda.venta))}</td></tr>`).join('')}</table></div>
<div class="panel"><h2>Vender repetidas</h2><p class="small muted">Solo se venden las repetidas, por la mitad de su valor. Siempre te queda una.</p>${d.length?`<table>${d.map(c=>`<tr><td>${esc(c.nombre)} <span class="small muted">x${own[c.id]} · ${esc(RZ[c.rareza].nombre)}</span></td><td class="n"><button data-vende="${esc(c.id)}">Vender por ${RC}${num(venta(c))}</button></td></tr>`).join('')}</table>`:'<p class="muted">No tienes cartas repetidas.</p>'}</div></div>`;
  el.querySelectorAll('[data-compra]').forEach(b=>b.onclick=()=>comprar('comprar_carta',{carta:b.dataset.compra},'Compra de la tienda',b));
  el.querySelectorAll('[data-sobre]').forEach(b=>b.onclick=()=>comprar('comprar_sobre',{tipo:b.dataset.sobre},b.dataset.sobre==='diario'?s.nombre:e.nombre,b));
  el.querySelectorAll('[data-vende]').forEach(b=>b.onclick=async()=>{b.disabled=true;try{const g=await rpc('vender_carta',{carta:b.dataset.vende});await refrescar();renderTienda();alertaEn('t-tienda','Vendida por '+g+' repucoins.',true)}catch(e){alertaEn('t-tienda',msgErr(e));b.disabled=false}});
}
async function comprar(fn,args,tit,btn){
  btn.disabled=true;
  try{const r=await rpc(fn,args);const res=ordenar(r.cartas.map(x=>({c:C(x.id),nueva:x.nueva,pts:x.puntos})));
    tiendaD=null;await refrescar();mostrar(tit,res)}
  catch(e){alertaEn('t-tienda',msgErr(e));tiendaD=null;await refrescar();renderTienda()}
}

/* ---------- top semanal ---------- */
let topCache=null;
async function renderTop(){
  const el=$('t-top');
  if(!yo){el.innerHTML='<p>Cargando…</p>';return}
  if(!topCache||Date.now()-topCache.t>15000){
    el.innerHTML='<p>Cargando…</p>';
    const [a,b]=await Promise.all([sb.rpc('top_semanal',{sem:yo.semana}),sb.rpc('top_semanal',{sem:yo.semana_ant})]);
    topCache={t:Date.now(),esta:a.data||[],ant:b.data||[]};if(tabAct!=='top')return;
  }
  for(const x of [...topCache.esta,...topCache.ant])if(x.alias)nombres[x.jugador]=x.alias;
  const tabla=l=>l.length?`<table><tr><th>#</th><th>Jugador</th><th class="n">Puntos</th></tr>${l.map((x,i)=>`<tr class="${x.jugador===uid?'yo':''}"><td>${i+1}</td><td>${esc(nombreTop(x.jugador))+(x.jugador===uid?" (tú)":"")}</td><td class="n">${num(x.puntos)}</td></tr>`).join('')}</table>`:'<p class="muted">Todavía nadie ha sumado puntos.</p>';
  const gan=topCache.ant[0];
  el.innerHTML=`<div class="panels"><div class="panel"><h2>Esta semana</h2><p class="small muted">Semana ${esc(yo.semana)}. Se cierra el domingo a las 23:59, hora española. Suman las aves nuevas que consigues (las repetidas no) y los duelos que ganas.</p>${tabla(topCache.esta)}</div>
<div class="panel"><h2>Semana pasada</h2>${gan?`<div class="msg">🏆 Ganador: <b>${esc(nombreTop(gan.jugador))}</b>. Su premio es un ave personalizada, sin puntos, que puede usar en los duelos.</div>`:''}${tabla(topCache.ant.slice(0,10))}</div>
${yo.es_admin?adminHTML(gan):''}</div>`;
  if($('pz'))$('pz').onclick=guardarCustom;
}
function adminHTML(gan){
  const ops=jugadores.filter(j=>j.alias).map(j=>`<option value="${esc(j.id)}" ${gan&&gan.jugador===j.id?'selected':''}>${esc(j.alias)}</option>`).join('');
  return `<div class="panel"><h2>Ave personalizada</h2><p class="small muted">Solo lo ves tú, como administrador. Elige al jugador y escribe el nombre del ave. Después pídeme que la complete: yo busco la foto, el canto y sus datos. Mientras tanto aparece en su pajarera como «en preparación».</p>
<div class="form"><label>Jugador<select id="pj">${ops}</select></label><label>Nombre del ave<input id="pn"></label></div>
<div class="row" style="margin-top:10px"><button class="pri" id="pz">Guardar</button><span id="pm" class="small"></span></div>
${CUSTOM.length?`<p class="small muted" style="margin-top:10px">Creadas: ${CUSTOM.map(c=>esc(c.nombre)+' para '+esc(nombre(c.dueno))+(c.pendiente?' (en preparación)':'')).join(', ')}</p>`:''}</div>`;
}
async function guardarCustom(){
  const pj=$('pj').value,pn=$('pn').value.trim();
  if(!pj||!pn)return $('pm').textContent='Falta el jugador o el nombre.';
  try{await rpc('crear_personalizada',{jugador:pj,nombre:pn});await cargarCustom();topCache=null;renderTop()}
  catch(e){$('pm').textContent=msgErr(e,'No se ha podido guardar.')}
}

/* ---------- general ---------- */
function renderMe(){if(!yo){$('me').innerHTML='';return}$('me').innerHTML=`${yo.alias?`<span class="al">${esc(yo.alias)}<button id="renom">cambiar</button></span>`:''}<b>${num(yo.puntos_semana)} pt</b>esta semana · ${BASE.filter(c=>owned()[c.id]).length}/${BASE.length} aves · <span class="mon">${RC}${num(yo.monedas)}</span> <button id="salir" class="salir">Salir</button>`;
  if($("renom"))$("renom").onclick=()=>puerta("nombre");$('salir').onclick=()=>sb.auth.signOut()}
function renderAll(){renderMe();if(tabAct==='sobres')renderSobres();if(tabAct==='col')renderCol();if(tabAct==='juegos')renderJuegos();if(tabAct==='duelos')renderDuelos();if(tabAct==='cambios')renderCambios();if(tabAct==='tienda')renderTienda();if(tabAct==='top')renderTop()}
function tab(t){tabAct=t;for(const x of ['sobres','col','juegos','duelos','cambios','tienda','top'])$('t-'+x).hidden=x!==t;document.querySelectorAll('nav button').forEach(b=>b.setAttribute('aria-current',b.dataset.t===t));if(t!=='duelos')cerrarDuelo();
  if(t==='juegos'&&juegos.t&&Date.now()-juegos.t>20000)juegos={};
  if(t==='duelos'&&yo)Promise.all([rpc('premios_hoy'),cargarDuelos()]).then(([n])=>{premiosHoy=n;if(tabAct==='duelos'&&!duActual)renderDuelos()}).catch(()=>{});
  if(t==='tienda')tiendaD=null;
  if(t==='cambios'&&yo)cargarCambios().then(()=>{if(tabAct==='cambios')renderCambios()});
  renderAll()}
document.querySelectorAll('nav button').forEach(b=>b.onclick=()=>tab(b.dataset.t));
addEventListener('keydown',e=>{if(e.key==='Escape'&&$('ov').classList.contains('on'))cerrar()});
$('ov').onclick=e=>{if(e.target.id==='ov')cerrar()};
/* cada 20 s: si el juego del día cambia de estado (abre o cierra) o cambia el día, se recarga */
setInterval(()=>{if(!yo)return;const v=ahora();
  if(v.fecha!==yo.hoy){refrescar().then(()=>{juegos={};renderAll()});return}
  if(tabAct==='juegos'&&juegos.silueta&&!$('ov').classList.contains('on')&&!document.activeElement?.closest?.('audio')){const g=juegos.silueta,e=estadoJuego(g);if(!prueba&&e!==g.estado)cargarJuegos();else if(g.estado==='antes')renderJuegos()}
},20000);
document.addEventListener('visibilitychange',()=>{if(document.visibilityState==='visible'&&yo){refrescar().then(()=>{juegos={};renderAll()})}});
if('serviceWorker' in navigator)addEventListener('load',()=>navigator.serviceWorker.register('sw.js').catch(()=>{}));
fetch('cartas.json').then(r=>r.json()).then(d=>{
  D=d;J=d.juego;BASE=d.cartas;d.rarezas.forEach(r=>RZ[r.id]=r);RZ.personalizada={id:'personalizada',nombre:'Personalizada',color:'#8a4fd6'};
  calcPts();renderAll();arrancar();
});
}
