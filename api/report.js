// Vercel server function: drafts the director Report with Claude.
// Runs on Vercel, so the AI key never reaches the browser.
// Needs these Environment Variables in Vercel:
//   SUPABASE_URL, SUPABASE_ANON_KEY, ANTHROPIC_API_KEY, (optional) ANTHROPIC_MODEL

const MODULES = ['DEV', 'BASIS', 'FINANCE', 'MM', 'EAM', 'SD', 'PS', 'SFC', 'DATA', 'OCM'];
const H = 3600e3, D = 24 * H;

module.exports = async (req, res) => {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });

  const { SUPABASE_URL, SUPABASE_ANON_KEY, ANTHROPIC_API_KEY } = process.env;
  const MODEL = process.env.ANTHROPIC_MODEL || 'claude-sonnet-5-5';
  if (!SUPABASE_URL || !SUPABASE_ANON_KEY || !ANTHROPIC_API_KEY) {
    return res.status(500).json({ error: 'server settings missing' });
  }

  const token = (req.headers.authorization || '').replace(/^Bearer\s+/i, '');
  if (!token) return res.status(401).json({ error: 'not signed in' });

  // Read data as the signed-in person, so the database access rules apply.
  const rest = async (path) => {
    const r = await fetch(`${SUPABASE_URL}/rest/v1/${path}`, {
      headers: { apikey: SUPABASE_ANON_KEY, Authorization: `Bearer ${token}` }
    });
    if (!r.ok) throw new Error(`database ${r.status}`);
    return r.json();
  };

  try {
    const body = typeof req.body === 'string' ? JSON.parse(req.body || '{}') : (req.body || {});
    const days = Math.min(31, Math.max(1, Number(body.days) || 3.5));
    const mod = MODULES.includes(body.module) ? body.module : '';

    const [member] = await rest('members?select=role,firm_id&limit=1');
    if (!member) return res.status(403).json({ error: 'no access' });
    if (member.role === 'client') return res.status(403).json({ error: 'staff only' });

    const [firm] = await rest(`firms?select=name,sla&id=eq.${member.firm_id}`);
    const sla = { High: 24, Medium: 72, Low: 120, ...(firm?.sla || {}) };
    const tickets = await rest(`tickets?select=id,code,title,client,module,priority,status,assignee,created_at,resolved_at${mod ? `&module=eq.${mod}` : ''}&order=created_at&limit=5000`);
    const notes = await rest('ticket_notes?select=ticket_id,body,created_at&order=created_at&limit=20000');
    const lastNote = {};
    for (const n of notes) lastNote[n.ticket_id] = n.body;

    const now = Date.now(), from = now - days * D;
    const dur = (ms) => { const h = ms / H; return h < 48 ? Math.round(h) + 'h' : Math.round(h / 24) + 'd'; };
    const isOpen = (t) => t.status !== 'Resolved' && t.status !== 'Closed';
    const slaState = (t) => {
      const created = Date.parse(t.created_at), due = created + (sla[t.priority] || 72) * H;
      const resolved = t.resolved_at ? Date.parse(t.resolved_at) : null;
      if (!isOpen(t)) return resolved && resolved <= due ? { l: 'Met' } : { l: 'Missed', over: (resolved || now) - due };
      if (now > due) return { l: 'Breached', over: now - due };
      if (now > due - (sla[t.priority] || 72) * H * 0.25) return { l: 'Due soon' };
      return { l: 'On track' };
    };

    const open = tickets.filter(isOpen);
    const resolved = tickets.filter((t) => !isOpen(t) && t.resolved_at);
    const newP = tickets.filter((t) => Date.parse(t.created_at) >= from);
    const resP = resolved.filter((t) => Date.parse(t.resolved_at) >= from);
    const base = resP.length ? resP : resolved;
    const met = base.filter((t) => slaState(t).l === 'Met').length;
    const comp = base.length ? Math.round((met / base.length) * 100) + '%' : 'n/a';
    const avg = base.length
      ? (base.reduce((s, t) => s + (Date.parse(t.resolved_at) - Date.parse(t.created_at)), 0) / base.length / D).toFixed(1) + ' days'
      : 'n/a';
    const breaching = open.filter((t) => slaState(t).l === 'Breached').length;

    const data = tickets
      .filter((t) => isOpen(t) || Date.parse(t.created_at) >= from || (t.resolved_at && Date.parse(t.resolved_at) >= from))
      .map((t) => {
        const s = slaState(t);
        return {
          id: t.code, client: t.client, module: t.module, priority: t.priority, status: t.status, title: t.title,
          assignee: t.assignee || 'unassigned', age: dur(now - Date.parse(t.created_at)), sla: s.l,
          overBy: s.over ? dur(s.over) : null, lastUpdate: lastNote[t.id] || null
        };
      });

    const prompt = `Write a post-go-live SAP support status update for the directors of ${firm?.name || 'the firm'}, an SAP partner firm${mod ? `, covering the ${mod} module only` : ''}. Period: last ${days} days. Today: ${new Date().toDateString()}.
Rules: plain, direct English. Short sentences. No hype, no filler, no emojis, no markdown symbols like # or **. Use only the data given; never invent tickets or numbers.
Plain headings on their own lines:
Headline (2 sentences: overall position and the one thing directors must know)
Numbers (bullets with "- ": new ${newP.length}, closed ${resP.length}, open ${open.length}, breaching SLA ${breaching}, SLA compliance ${comp}, average resolution ${avg})
Breaches and risks (each breached or due-soon ticket: ID, client, module, what it is, how late, owner)
Client by client (one line per client with open work)
Decisions or help needed from directors (only if the data supports it; otherwise say none)
Next actions (3 bullets max)
Tickets JSON: ${JSON.stringify(data)}`;

    const ai = await fetch('https://api.anthropic.com/v1/messages', {
      method: 'POST',
      headers: {
        'content-type': 'application/json',
        'x-api-key': ANTHROPIC_API_KEY,
        'anthropic-version': '2023-06-01'
      },
      body: JSON.stringify({ model: MODEL, max_tokens: 1500, messages: [{ role: 'user', content: prompt }] })
    });
    const out = await ai.json();
    if (!ai.ok) return res.status(502).json({ error: out?.error?.message || `AI error ${ai.status}` });
    const text = (out.content || []).filter((c) => c.type === 'text').map((c) => c.text).join('\n').trim();
    return res.status(200).json({ text });
  } catch (e) {
    return res.status(500).json({ error: e.message || 'unexpected error' });
  }
};
