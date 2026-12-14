// Renders data/verifiers.json and data/totals.json, written by analysis/verifiers.sql.
{
  const PAGE = 200
  const fmt = d3.format(',')
  const pct = (n, d) => (d ? (100 * n) / d : 0)
  const pctText = (v) => (v >= 10 ? v.toFixed(0) : v >= 0.1 ? v.toFixed(1) : v > 0 ? '<0.1' : '0') + '%'
  const short = (a) => (a && a.startsWith('0x') ? a.slice(0, 8) + '…' + a.slice(-4) : a || '')
  const addr = (a) => (a && a.startsWith('0x') ? `<a class="mono" href="https://etherscan.io/address/${a}" target="_blank" rel="noopener" title="${a}">${short(a)}</a>` : `<span class="muted">${a || ''}</span>`)
  const esc = (s) => String(s ?? '').replace(/&/g, '&amp;').replace(/</g, '&lt;')

  function sparkline(values, w = 80, h = 18) {
    const max = Math.max(1, ...values)
    const pts = values.map((v, i) => `${((i / (values.length - 1)) * w).toFixed(1)},${(h - 1 - (v / max) * (h - 2)).toFixed(1)}`)
    return `<svg width="${w}" height="${h}" aria-hidden="true"><polyline fill="none" stroke="currentColor" stroke-width="1.2" points="${pts.join(' ')}"/></svg>`
  }
  const gasText = (v) => (v.distinct_gas === 1 ? `always ${fmt(v.min_gas)}` : `${fmt(v.min_gas)}–${fmt(v.max_gas)}`)

  const COLS = [
    { key: 'rank', label: '#', num: true, get: (v) => v.rank },
    { key: 'verifier', label: 'Verifier', get: (v) => v.verifier, html: (v) => addr(v.verifier) },
    { key: 'calls', label: 'Calls', num: true, get: (v) => v.calls, html: (v, t) => `${fmt(v.calls)}<span class="bar" style="width:${Math.max(1, pct(v.calls, t.maxCalls) * 0.6)}px"></span>` },
    { key: 'pcalls', label: '% calls', num: true, get: (v) => v.calls, html: (v, t) => pctText(pct(v.calls, t.calls)) },
    { key: 'cum', label: 'Cum. % calls', num: true, get: (v) => v.cum, html: (v) => pctText(v.cum) },
    { key: 'txs', label: 'Txs', num: true, get: (v) => v.txs, html: (v) => fmt(v.txs) },
    { key: 'ptxs', label: '% txs', num: true, get: (v) => v.txs, html: (v, t) => pctText(pct(v.txs, t.txs)) },
    { key: 'signers', label: 'Signers', num: true, get: (v) => v.signers, html: (v) => fmt(v.signers) },
    { key: 'origin', label: 'Signer is sender', num: true, get: (v) => pct(v.signer_is_origin, v.recoveries), html: (v) => pctText(pct(v.signer_is_origin, v.recoveries)) },
    { key: 'contexts', label: 'Addresses running it', num: true, get: (v) => v.contexts, html: (v) => fmt(v.contexts) },
    { key: 'gas', label: 'Gas forwarded', get: (v) => v.min_gas, cls: 'gas', html: (v) => gasText(v) },
    { key: 'sel', label: 'Top selector', get: (v) => v.top_selectors?.[0]?.selector, html: (v) => topOne(v.top_selectors, 'selector', v.calls, (s) => `<span class="mono">${esc(s)}</span>`) },
    { key: 'txto', label: 'Top tx target', get: (v) => v.top_tx_to?.[0]?.tx_to, html: (v) => topOne(v.top_tx_to, 'tx_to', v.calls, addr) },
    { key: 'trend', label: 'Trend', get: (v) => 0, html: (v) => sparkline(v.trend) },
  ]
  function topOne(list, k, total, render) {
    const t = list?.[0]
    return t ? `${render(t[k])} <span class="muted small">${pctText(pct(t.calls, total))}</span>` : ''
  }

  const state = { sort: 'calls', desc: true, q: '', shown: PAGE, open: null }
  let all = [], totals = {}

  function rows() {
    const q = state.q.toLowerCase()
    let r = all.filter((v) =>
      (!q || v.verifier.includes(q) || v.top_selectors?.some((s) => s.selector?.includes(q)) || v.top_tx_to?.some((t) => t.tx_to?.includes(q))))
    const col = COLS.find((c) => c.key === state.sort)
    r = r.slice().sort((a, b) => {
      const x = col.get(a), y = col.get(b)
      const c = typeof x === 'string' || typeof y === 'string' ? String(x ?? '').localeCompare(String(y ?? '')) : (x ?? -1) - (y ?? -1)
      return state.desc ? -c : c
    })
    return r
  }

  function detail(v) {
    const list = (items, k, render) => (items || []).map((t) => `<div>${render(t[k])} <span class="muted">${fmt(t.calls)} calls, ${pctText(pct(t.calls, v.calls))}</span></div>`).join('')
    return `<tr class="detail"><td colspan="${COLS.length}"><div class="detail-grid">
      <div><div class="muted small">Verifier</div><div class="mono">${addr(v.verifier)} <span class="muted">${esc(v.verifier)}</span></div>
        <div class="muted small" style="margin-top:8px">Blocks</div><div>${fmt(v.first_block)} to ${fmt(v.last_block)}</div>
        <div class="muted small" style="margin-top:8px">Recoveries</div><div>${fmt(v.recoveries)} of ${fmt(v.calls)} calls; ${pctText(pct(v.cold, v.recoveries))} with a cold signer; signer is the calling context in ${pctText(pct(v.signer_is_context, v.recoveries))}</div></div>
      <div><div class="muted small">Selectors of the calling frame</div>${list(v.top_selectors, 'selector', (s) => `<span class="mono">${esc(s)}</span>`)}
        <div class="muted small" style="margin-top:8px">Transaction targets</div>${list(v.top_tx_to, 'tx_to', addr)}</div>
      <div><div class="muted small">Calls per ${fmt(Math.round((totals.last_block - totals.first_block + 1) / 20))} blocks</div><div class="trend-chart"></div></div>
    </div></td></tr>`
  }

  function render() {
    const r = rows()
    document.getElementById('count').textContent = `${fmt(r.length)} verifiers, ${fmt(d3.sum(r, (v) => v.calls))} calls (${pctText(pct(d3.sum(r, (v) => v.calls), totals.calls))})`
    document.getElementById('head').innerHTML = COLS.map((c) => `<th class="${c.num ? 'num' : ''}" data-key="${c.key}" ${state.sort === c.key ? `aria-sort="${state.desc ? 'descending' : 'ascending'}"` : ''}>${c.label}${state.sort === c.key ? (state.desc ? ' ↓' : ' ↑') : ''}</th>`).join('')
    const t = { calls: totals.calls, txs: totals.txs, maxCalls: all[0]?.calls || 1 }
    document.getElementById('body').innerHTML = r.slice(0, state.shown).map((v) =>
      `<tr class="row ${state.open === v.verifier ? 'open' : ''}" data-v="${esc(v.verifier)}">${COLS.map((c) => `<td class="${c.num ? 'num' : ''} ${c.cls || ''}">${c.html ? c.html(v, t) : esc(c.get(v))}</td>`).join('')}</tr>` +
      (state.open === v.verifier ? detail(v) : '')).join('')
    const open = r.find((v) => v.verifier === state.open)
    const chart = document.querySelector('.trend-chart')
    if (open && chart) chart.append(Plot.plot({ height: 140, width: 300, marginLeft: 50, x: { label: 'bucket' }, y: { label: 'calls', grid: true },
      marks: [Plot.barY(open.trend.map((n, i) => ({ i, n })), { x: 'i', y: 'n', fill: 'currentColor', fillOpacity: 0.6 })] }))
    const more = document.getElementById('more')
    more.hidden = r.length <= state.shown
    more.textContent = `Show ${Math.min(PAGE, r.length - state.shown)} more`
  }

  function header() {
    document.getElementById('scope').textContent = `Blocks ${fmt(totals.first_block)} to ${fmt(totals.last_block)}. Run and query are named in the repository's RUNS.md and analysis/verifiers.sql.`
    const top = (n) => pctText(all[Math.min(n, all.length) - 1]?.cum ?? 0)
    document.getElementById('stats').innerHTML = [
      ['Calls to 0x01', fmt(totals.calls)], ['Transactions', fmt(totals.txs)], ['Verifiers', fmt(totals.verifiers)],
      ['Distinct signers', fmt(totals.signers)], ['Top 10 verifiers', `${top(10)} of calls`], ['Top 100 verifiers', `${top(100)} of calls`],
    ].map(([k, v]) => `<div class="muted small">${k}<span style="color:var(--fg)">${v}</span></div>`).join('')
    const pts = all.map((v) => ({ rank: v.rank, cum: v.cum }))
    document.getElementById('concentration').append(Plot.plot({
      height: 200, marginLeft: 50, width: Math.min(720, document.body.clientWidth - 48),
      x: { type: 'log', label: 'verifiers, ranked by calls', grid: true }, y: { label: 'cumulative % of calls', domain: [0, 100], grid: true },
      marks: [Plot.line(pts, { x: 'rank', y: 'cum', stroke: 'currentColor' }), Plot.ruleY([0]), Plot.tip(pts, Plot.pointerX({ x: 'rank', y: 'cum', title: (d) => `top ${fmt(d.rank)}: ${pctText(d.cum)} of calls` }))],
    }))
  }

  document.getElementById('head').addEventListener('click', (e) => {
    const k = e.target.closest('th')?.dataset.key
    if (!k) return
    state.desc = state.sort === k ? !state.desc : k !== 'verifier'
    state.sort = k
    render()
  })
  document.getElementById('body').addEventListener('click', (e) => {
    if (e.target.closest('a')) return
    const tr = e.target.closest('tr.row')
    if (!tr) return
    state.open = state.open === tr.dataset.v ? null : tr.dataset.v
    render()
  })
  document.getElementById('q').addEventListener('input', (e) => { state.q = e.target.value.trim(); state.shown = PAGE; render() })
  document.getElementById('more').addEventListener('click', () => { state.shown += PAGE; render() })

  Promise.all([fetch('data/verifiers.json').then((r) => r.json()), fetch('data/totals.json').then((r) => r.json())]).then(([v, t]) => {
    totals = t[0]
    let cum = 0
    all = v.map((x, i) => ({ ...x, rank: i + 1, cum: (cum += pct(x.calls, totals.calls)) }))
    header()
    render()
  })
}
