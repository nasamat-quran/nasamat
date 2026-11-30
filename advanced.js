/* Central services. Uses the existing palette, cards, forms and section layout. */
(() => {
  'use strict';
  const state = { draws: [], status: null, phone: false, busy: false, lastPoll: 0 };
  const h = esc;
  const errorText = e => /permission|session/.test(String(e.message)) ? 'انتهت الجلسة أو ليست لديك الصلاحية.' : /rate/.test(String(e.message)) ? 'محاولات كثيرة، حاولي لاحقًا.' : 'تعذّر إتمام الطلب. تحققي من الاتصال وأعيدي المحاولة.';
  const mergeResults = () => {
    S.pub = S.pub || {};
    const days = new Set(state.draws.map(x => x.date));
    S.pub.draws = (S.pub.draws || []).filter(x => !x.central && !days.has(x.date)).concat(state.draws);
  };
  const oldApply = applyShared;
  applyShared = function (data) { const changed = oldApply(data); mergeResults(); return changed; };
  const oldLast = lastAuto;
  lastAuto = function () {
    if (!state.draws.length) return oldLast();
    const x = state.draws[state.draws.length - 1];
    return { ...x, w: (x.w || []).join('، '), loc: 0 };
  };
  async function refresh() {
    if (state.busy || document.hidden || !navigator.onLine) return;
    state.busy = true;
    try {
      const draws = await rpc('nasamat_central_results');
      const changed = JSON.stringify(draws) !== JSON.stringify(state.draws);
      state.draws = draws; mergeResults(); state.lastPoll = Date.now();
      if (changed && ['lottery', 'home'].includes(cur)) R[cur]();
      if (isAdm() && svTok() && cur === 'admin') {
        state.status = await rpc('nasamat_control_status', { p_tok: svTok() });
        const box = $('nq-control-body'); if (box) box.innerHTML = statusHTML();
      }
    } catch (e) {
      const box = $('nq-control-error'); if (box) box.textContent = errorText(e);
    } finally { state.busy = false; }
  }
  // Polling displays a server result; it never selects a winner on a client.
  revealAuto = async function () {
    if (Date.now() - state.lastPoll < 10000) return;
    const previous = state.draws.at(-1)?.id;
    await refresh();
    const x = state.draws.at(-1);
    if (x && x.id !== previous && !localStorage.getItem('nq_seen_' + x.id)) {
      localStorage.setItem('nq_seen_' + x.id, '1');
      goldScreen({ w: x.w.join('، '), title: x.title, n: x.n });
    }
  };
  function statusHTML() {
    const s = state.status;
    if (!s) return '<p class="muted">جارٍ قراءة حالة الخادم…</p>';
    return `<div class="stats">${[['المشاركات',s.participants],['الإجابات',s.answers],['إجابات اليوم',s.today_answers],['القرعات المركزية',s.draws]].map(([label,value])=>`<div class="stat"><b>${AR(value||0)}</b><span>${label}</span></div>`).join('')}</div>
      <p>${s.settings_ready ? '✅ الإعدادات منشورة' : '⏳ احفظي إعدادات المسابقة لنشرها على الخادم.'} • ${AR(s.questions||0)} سؤال منشور.</p>
      <p class="small muted">القرعة تعمل من الخادم حسب الموعد المنشور (الافتراضي ١١ مساءً بتوقيت الرياض). يلزم سؤال اختيار من متعدد منشور لذلك اليوم. لا تُسحب قرعة عند غياب سؤال أو إجابات مؤهلة.</p>
      <p class="small">آخر نسخة داخل قاعدة البيانات: ${s.last_backup ? h(new Date(s.last_backup).toLocaleString('ar-SA',{timeZone:'Asia/Riyadh'})) : 'لم تُسجّل بعد'}.</p>
      <p class="small muted">هذه النسخة للحماية من التعديل العرضي؛ النسخ المنفصلة واختبار استعادة الكوارث ما زالا بحاجة إلى إعداد.</p>
      <p class="small">التحقق برسالة جوال: ${state.phone?'مفعّل لدى مزوّد الخدمة':'غير مفعّل بعد'}.</p>`;
  }
  const oldExtra = extraAdminHTML;
  extraAdminHTML = function () {
    return oldExtra() + `<details data-sec="central"><summary>غرفة التحكم والقرعة المركزية</summary><div id="nq-control-body">${statusHTML()}</div><p id="nq-control-error" role="status"></p><button class="btn sm sec" data-act="nq-refresh">تحديث الحالة</button></details>
      <details data-sec="central-prizes"><summary>جوائز القرعات المركزية</summary><div id="nq-prizes">${prizesHTML()}</div></details>
      ${role()==='super'?'<details data-sec="support"><summary>الدعم الفني</summary><button class="btn sm sec" data-act="nq-support-list">عرض الطلبات</button><div id="nq-support-list"></div></details>':''}`;
  };
  function prizesHTML() {
    if (!state.draws.length) return '<p class="muted">تظهر الفائزات هنا بعد أول قرعة مركزية.</p>';
    return state.draws.slice().reverse().map(d => d.wp.map((pid,i) => {
      const p = (state.status?.prizes||[]).find(x=>x.draw_day===d.date&&x.winner_pid===pid)||{};
      const key = d.date+'-'+pid;
      return `<div class="card"><b>${h(d.w[i])}</b><p class="small">${h(d.date)}</p>
        <label for="gift-${key}">الجائزة</label><input id="gift-${key}" maxlength="150" value="${h(p.title||'')}">
        <label><input type="checkbox" id="given-${key}" style="width:auto" ${p.delivered?'checked':''}> تم التسليم</label>
        <label for="note-${key}">ملاحظة</label><input id="note-${key}" maxlength="1000" value="${h(p.note||'')}">
        ${can('prize')?`<button class="btn sm" data-nq-prize="${key}" data-day="${d.date}" data-pid="${pid}">حفظ الجائزة</button>`:''}</div>`;
    }).join('')).join('');
  }
  ACT['nq-refresh'] = refresh;
  ACT['nq-support-list'] = async () => {
    try {
      const rows = await rpc('nasamat_support_admin',{p_tok:svTok()});
      $('nq-support-list').innerHTML = rows.map(r=>`<div class="card"><b>${h(r.category)} — ${r.status==='resolved'?'مغلق':'مفتوح'}</b><p>${h(r.message)}</p><textarea id="reply-${r.id}" maxlength="1500">${h(r.reply)}</textarea><button class="btn sm" data-nq-reply="${r.id}">حفظ الرد وإغلاق الطلب</button></div>`).join('')||'<p>لا توجد طلبات.</p>';
    } catch(e) { toast(errorText(e)); }
  };
  document.addEventListener('click', async e => {
    const prize=e.target.closest('[data-nq-prize]'), reply=e.target.closest('[data-nq-reply]');
    if (!prize && !reply) return;
    const button=prize||reply; button.disabled=true;
    try {
      if (prize) {
        const key=prize.dataset.nqPrize;
        await rpc('nasamat_prize_save',{p_tok:svTok(),p_day:prize.dataset.day,p_pid:prize.dataset.pid,p_title:$('gift-'+key).value,p_delivered:$('given-'+key).checked,p_note:$('note-'+key).value});
        toast('حُفظت الجائزة على الخادم');
      } else {
        await rpc('nasamat_support_admin',{p_tok:svTok(),p_id:reply.dataset.nqReply,p_reply:$('reply-'+reply.dataset.nqReply).value,p_status:'resolved'});
        toast('حُفظ الرد'); await ACT['nq-support-list']();
      }
    } catch(e) { toast(errorText(e)); } finally { button.disabled=false; }
  });
  // Participant support is private to the bearer of the registration ticket.
  const oldQuestion=rQuestion;
  rQuestion=function(){oldQuestion();const box=$('question');if(!box)return;
    if(me())box.insertAdjacentHTML('beforeend','<details class="card"><summary>الدعم الفني</summary><label for="nq-help-kind">نوع المشكلة</label><select id="nq-help-kind"><option value="login">الدخول</option><option value="answers">الإجابات</option><option value="registration">التسجيل</option><option value="other">أخرى</option></select><label for="nq-help-text">وصف المشكلة — لا تكتبي رقمًا سريًا</label><textarea id="nq-help-text" maxlength="1500"></textarea><button class="btn sm" data-act="nq-help-send">إرسال الطلب</button> <button class="btn sm sec" data-act="nq-help-mine">طلباتي</button><div id="nq-help-results"></div></details>');
    else box.insertAdjacentHTML('beforeend',`<details class="card"><summary>استعادة الحساب من جهاز آخر</summary>${state.phone?'<label for="nq-phone">رقم الجوال</label><input id="nq-phone" type="tel" autocomplete="tel" placeholder="05xxxxxxxx"><button class="btn sm" data-act="nq-otp-send">إرسال رمز التحقق</button><label for="nq-code">رمز التحقق</label><input id="nq-code" inputmode="numeric" autocomplete="one-time-code" maxlength="6"><button class="btn sm" data-act="nq-otp-verify">تحقق واستعادة الحساب</button>':'<p>الاستعادة برمز الجوال لم تُفعّل بعد. استخدمي جهاز التسجيل السابق، أو تواصلي مع إدارة المسابقة. لا تعيدي التسجيل لفقدان الحساب.</p>'}<p id="nq-auth-message" role="status"></p></details>`);
  };
  R.question=rQuestion;
  ACT['nq-help-send']=async()=>{try{const ticket=me()?.ticket;if(!ticket)return;await rpc('nasamat_support',{p_ticket:ticket,p_category:$('nq-help-kind').value,p_message:$('nq-help-text').value});$('nq-help-text').value='';toast('وصل طلبك إلى الإدارة');await ACT['nq-help-mine']();}catch(e){toast(errorText(e));}};
  ACT['nq-help-mine']=async()=>{try{const rows=await rpc('nasamat_support_mine',{p_ticket:me()?.ticket});$('nq-help-results').innerHTML=rows.map(r=>`<div class="item" style="display:block"><p>${h(r.message)}</p><p>${r.reply?h(r.reply):'بانتظار رد الإدارة'}</p></div>`).join('')||'<p>لا توجد طلبات.</p>';}catch(e){toast(errorText(e));}};
  let pendingPhone='';
  async function authRequest(route,data){const res=await fetch(SUPABASE_URL+'/auth/v1/'+route,{method:'POST',headers:{apikey:SUPABASE_KEY,'Content-Type':'application/json'},body:JSON.stringify(data)});const body=await res.json();if(!res.ok)throw new Error('auth failed');return body;}
  ACT['nq-otp-send']=async()=>{const mobile=toEn($('nq-phone').value).replace(/\D/g,'');if(!/^05\d{8}$/.test(mobile))return toast('اكتبي رقمًا سعوديًا يبدأ بـ 05.');try{pendingPhone='+966'+mobile.slice(1);await authRequest('otp',{phone:pendingPhone,create_user:true});$('nq-auth-message').textContent='أُرسل الرمز. لا تشاركيه مع أي شخص.';}catch{$('nq-auth-message').textContent='تعذّر إرسال الرمز. تحققي من الرقم أو حاولي لاحقًا.';}};
  ACT['nq-otp-verify']=async()=>{if(!pendingPhone)return toast('أرسلي رمز التحقق أولًا.');try{
    const session=await authRequest('verify',{phone:pendingPhone,token:toEn($('nq-code').value).trim(),type:'sms'});
    const ticket=uuid();
    const res=await fetch(SUPABASE_URL+'/rest/v1/rpc/nasamat_verified_account',{method:'POST',headers:{apikey:SUPABASE_KEY,Authorization:'Bearer '+session.access_token,'Content-Type':'application/json'},body:JSON.stringify({p_ticket:ticket})});
    if(!res.ok)throw new Error('recovery failed');const account=await res.json();
    if(account.name in Object.prototype)throw new Error('invalid name');
    const answers=account.answers.map(a=>{const q=S.questions.find(q=>qDate(q)===a.day&&qRaw(q)===a.q);return{qid:q?.id||'restored-'+a.day,a:a.a,correct:q?gradeSafe(q,a.a):false,ts:at(a.day,'12:00'),raw:a.q,day:a.day};});
    S.users[account.name]={...(S.users[account.name]||{}),mobile:account.mobile,city:account.city,answers,reg:account.reg,ticket};S.currentUser=account.name;
    localStorage.setItem(STORAGE_KEY+'_ticket_'+account.name+'_'+account.mobile,ticket);saveNow();toast('استُعيد حسابك وإجاباتك');show_('question');
  }catch{$('nq-auth-message').textContent='تعذّر التحقق أو لا يوجد حساب سابق بهذا الرقم. راجعي الرمز أو تواصلي مع الإدارة.';}};
  // Winner card exports use the approved image and do not add sound.
  const oldGold=goldScreen;
  goldScreen=function(data){oldGold(data);const box=document.querySelector('#gold .center-row');if(box){const button=document.createElement('button');button.className='btn sm gold';button.textContent='حفظ بطاقة الفائزة';button.onclick=()=>winnerCard(data);box.appendChild(button);}};
  async function winnerCard(data){try{
    await document.fonts.ready;const img=new Image();img.src='assets/nasamat-share-img-4159-v3.jpeg';await img.decode();
    const canvas=document.createElement('canvas');canvas.width=1284;canvas.height=1284;const ctx=canvas.getContext('2d');ctx.fillStyle='#395a79';ctx.fillRect(0,0,1284,1284);ctx.drawImage(img,0,0,1284,900);ctx.direction='rtl';ctx.textAlign='center';ctx.fillStyle='#fff';ctx.font='700 44px Tajawal';ctx.fillText('مبارك للفائزة',642,970);ctx.fillStyle='#f0e6c8';ctx.font='900 58px Tajawal';ctx.fillText(data.w,642,1060,1160);ctx.fillStyle='#fff';ctx.font='32px Tajawal';ctx.fillText(data.title||'',642,1140,1160);canvas.toBlob(blob=>{if(!blob)return;const a=document.createElement('a');const url=URL.createObjectURL(blob);a.href=url;a.download='nasamat-winner.png';a.click();setTimeout(()=>URL.revokeObjectURL(url),1000);},'image/png');
  }catch{toast('تعذّر حفظ البطاقة. أعيدي المحاولة.');}}
  // Install help lives inside existing content, not a new floating control.
  const install=document.createElement('details');install.className='card';install.innerHTML='<summary>تثبيت التطبيق على الجوال</summary><p>الآيفون: افتحي الرابط في Safari، ثم مشاركة ← إضافة إلى الشاشة الرئيسية. الأندرويد: من قائمة المتصفح اختاري تثبيت التطبيق أو إضافة إلى الشاشة الرئيسية.</p><p class="small muted">الإشعارات تتطلب سماحك ودعم الجهاز. التنبيهات داخل التطبيق تعمل أثناء فتحه؛ الإشعارات عند إغلاقه لم تُفعّل بعد.</p>';
  document.querySelector('footer')?.prepend(install);
  fetch(SUPABASE_URL+'/auth/v1/settings',{headers:{apikey:SUPABASE_KEY}}).then(r=>r.json()).then(data=>{state.phone=!!data.external?.phone;if(cur==='question'&&!me())rQuestion();}).catch(()=>{});
  refresh();setInterval(refresh,15000);addEventListener('online',refresh);document.addEventListener('visibilitychange',()=>{if(!document.hidden)refresh();});
  if(cur==='question')rQuestion();
})();
