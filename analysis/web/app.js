// Renders data/verifiers.json and data/totals.json, written by analysis/verifiers.sql, and
// data/names.json and data/signatures.json, written by analysis/sourcify_names.sql.
{
  const PAGE = 200
  const fmt = d3.format(',')
  const pct = (n, d) => (d ? (100 * n) / d : 0)
  const pctText = (v) => (v >= 10 ? v.toFixed(0) : v >= 0.1 ? v.toFixed(1) : v > 0 ? '<0.1' : '0') + '%'
  const short = (a) => (a && a.startsWith('0x') ? a.slice(0, 8) + '…' + a.slice(-4) : a || '')
  const addr = (a) => (a && a.startsWith('0x') ? `<a class="mono" href="https://etherscan.io/address/${a}" target="_blank" rel="noopener" title="${a}">${short(a)}</a>` : `<span class="muted">${a || ''}</span>`)
  const esc = (s) => String(s ?? '').replace(/&/g, '&amp;').replace(/</g, '&lt;')

  const COLS = [
    { key: 'verifier', label: 'Verifier', get: (v) => v.verifier, html: (v) => addr(v.verifier) },
    { key: 'name', label: 'Contract name (Sourcify)', get: (v) => v.name, html: (v) => (v.name ? `<span title="${esc(v.fully_qualified_name)}">${esc(v.name)}</span>` : '<span class="muted">—</span>') },
    { key: 'calls', label: 'Calls', num: true, get: (v) => v.calls, html: (v, t) => `${fmt(v.calls)}<span class="bar" style="width:${Math.max(1, pct(v.calls, t.maxCalls) * 0.6)}px"></span>` },
    { key: 'pcalls', label: '% calls', num: true, get: (v) => v.calls, html: (v, t) => pctText(pct(v.calls, t.calls)) },
  ]

  const state = { sort: 'calls', desc: true, q: '', shown: PAGE, open: null }
  let all = [], totals = {}, sigs = new Map()

  function rows() {
    const q = state.q.toLowerCase()
    let r = all.filter((v) =>
      (!q || v.verifier.includes(q) || v.selectors?.some((s) => s.selector?.includes(q)) || v.top_tx_to?.some((t) => t.tx_to?.includes(q))))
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
      <div><div class="muted small">Transaction targets</div>${list(v.top_tx_to, 'tx_to', addr)}</div>
      <div><div class="muted small">Calls per ${fmt(Math.round((totals.last_block - totals.first_block + 1) / 20))} blocks</div><div class="trend-chart"></div></div>
    </div></td></tr>`
  }

  // One sub-row per selector of the calling frame. Its signature comes from the verifier's own
  // verified ABI when it has one; otherwise it lists other Sourcify functions with that selector,
  // which can be unrelated collisions, so they are marked and capped.
  function sigHtml(g) {
    if (!g) return '<span class="muted">—</span>'
    if (g.from_abi) return g.signatures.map(esc).join('<br>')
    const more = g.signatures.length > 3 ? `<br>+${g.signatures.length - 3} more` : ''
    return `<span class="muted" title="Not from this verifier's verified ABI: other contracts' functions with this selector">? ${g.signatures.slice(0, 3).map(esc).join('<br>? ')}${more}</span>`
  }
  function subrows(v) {
    return (v.selectors || []).map((s) => {
      return `<tr class="sub"><td class="mono">↳ ${esc(s.selector || '(empty)')}</td>
        <td class="mono sig">${sigHtml(sigs.get(v.verifier + s.selector))}</td>
        <td class="num">${fmt(s.calls)}</td><td class="num muted">${pctText(pct(s.calls, v.calls))} of verifier</td></tr>`
    }).join('')
  }

  function render() {
    const r = rows()
    document.getElementById('count').textContent = `${fmt(r.length)} verifiers, ${fmt(d3.sum(r, (v) => v.calls))} calls (${pctText(pct(d3.sum(r, (v) => v.calls), totals.calls))})`
    document.getElementById('head').innerHTML = COLS.map((c) => `<th class="${c.num ? 'num' : ''}" data-key="${c.key}" ${state.sort === c.key ? `aria-sort="${state.desc ? 'descending' : 'ascending'}"` : ''}>${c.label}${state.sort === c.key ? (state.desc ? ' ↓' : ' ↑') : ''}</th>`).join('')
    const t = { calls: totals.calls, txs: totals.txs, maxCalls: all[0]?.calls || 1 }
    document.getElementById('body').innerHTML = r.slice(0, state.shown).map((v) =>
      `<tr class="row ${state.open === v.verifier ? 'open' : ''}" data-v="${esc(v.verifier)}">${COLS.map((c) => `<td class="${c.num ? 'num' : ''} ${c.cls || ''}">${c.html ? c.html(v, t) : esc(c.get(v))}</td>`).join('')}</tr>` +
      (state.open === v.verifier ? subrows(v) + detail(v) : '')).join('')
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

  const load = (f) => fetch(`data/${f}`, { cache: 'no-cache' }).then((r) => r.json())
  Promise.all([load('verifiers.json'), load('totals.json'), load('names.json'), load('signatures.json')]).then(([v, t, n, g]) => {
    sigs = new Map(g.map((x) => [x.verifier + x.selector, x]))
    totals = t[0]
    const names = new Map(n.map((x) => [x.verifier, x]))
    let cum = 0
    all = v.map((x, i) => ({ ...x, ...names.get(x.verifier), rank: i + 1, cum: (cum += pct(x.calls, totals.calls)) }))
    header()
    render()
  })
}
