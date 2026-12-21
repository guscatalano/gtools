(async function () {
  const main = document.getElementById('tools');
  const codeEl = document.getElementById('command-text');
  const preEl = codeEl.parentElement;
  const noteEl = document.getElementById('command-note');
  const copyBtn = document.getElementById('copy');
  const tabs = [...document.querySelectorAll('.tabs [role=tab]')];

  let catalog;
  try {
    const res = await fetch('catalog.json', { cache: 'no-cache' });
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    catalog = await res.json();
  } catch (err) {
    main.innerHTML = '';
    const p = document.createElement('p');
    p.className = 'error';
    p.textContent = `The tool list didn't load (${err.message}). Reload the page to try again.`;
    main.append(p);
    return;
  }

  const site = catalog.siteUrl.replace(/\/$/, '');
  const available = catalog.tools.filter(t => t.status === 'available');
  const soon = catalog.tools.filter(t => t.status === 'soon');
  const byId = new Map(available.map(t => [t.id, t]));
  const selected = new Set(location.hash.slice(1).split(',').filter(id => byId.has(id)));
  let via = 'ps';

  // --- formatting ----------------------------------------------------------------------------

  const fmtSize = bytes => bytes >= 1e6 ? `${Math.round(bytes / 1e6)} MB` : `${Math.max(1, Math.round(bytes / 1e3))} KB`;
  const fmtDate = iso => new Date(iso).toLocaleDateString(undefined, { year: 'numeric', month: 'short', day: 'numeric' });
  const extOf = name => name.slice(name.lastIndexOf('.'));
  const kindLabel = { msi: 'installer', nsis: 'installer', portable: 'no install needed', zip: 'zip, no install needed' };

  // --- tool list -----------------------------------------------------------------------------

  const template = document.getElementById('tool-row');
  main.innerHTML = '';

  for (const cat of catalog.categories) {
    const tools = available.filter(t => t.category === cat.id);
    if (!tools.length) continue;
    const section = document.createElement('section');
    section.className = 'group';
    const h2 = document.createElement('h2');
    h2.textContent = cat.name;
    const ul = document.createElement('ul');
    section.append(h2, ul);

    for (const t of tools) {
      const li = template.content.firstElementChild.cloneNode(true);
      const box = li.querySelector('input');
      box.value = t.id;
      box.checked = selected.has(t.id);
      box.setAttribute('aria-describedby', `sum-${t.id}`);
      li.classList.toggle('is-selected', box.checked);
      li.querySelector('.tool-name').textContent = t.name;
      const sum = li.querySelector('.tool-summary');
      sum.id = `sum-${t.id}`;
      sum.textContent = t.summary;

      const x64 = t.windows.x64;
      const main64 = x64.files[0];
      const meta = li.querySelector('.tool-meta');
      const v = document.createElement('strong');
      v.textContent = `v${t.version}`;
      meta.append(v, document.createElement('br'), `${fmtDate(t.published)}`, document.createElement('br'), kindLabel[x64.kind] || x64.kind);

      const dl = li.querySelector('.download');
      dl.href = main64.url;
      dl.textContent = `Download ${extOf(main64.as)}`;
      dl.title = `${main64.name}, ${fmtSize(main64.size)}`;
      dl.setAttribute('aria-label', `Download ${t.name} ${extOf(main64.as)} (${fmtSize(main64.size)})`);

      const alt = li.querySelector('.alt');
      if (t.windows.arm64) {
        alt.href = t.windows.arm64.files[0].url;
        alt.textContent = 'ARM64';
        alt.setAttribute('aria-label', `Download ${t.name} for ARM64`);
      } else if (t.platforms.length > 1) {
        alt.href = t.releaseUrl;
        alt.textContent = t.platforms.includes('linux') ? 'macOS, Linux' : 'macOS';
        alt.setAttribute('aria-label', `${t.name} for ${alt.textContent}`);
      } else {
        alt.remove();
      }

      const src = li.querySelector('.source');
      src.href = t.repoUrl;
      src.setAttribute('aria-label', `${t.name} source on GitHub`);

      box.addEventListener('change', () => {
        box.checked ? selected.add(t.id) : selected.delete(t.id);
        li.classList.toggle('is-selected', box.checked);
        render(true);
      });
      ul.append(li);
    }
    main.append(section);
  }

  if (soon.length) {
    const section = document.createElement('section');
    section.className = 'group soon';
    section.innerHTML = '<h2>Coming soon</h2><p>These work but don\'t have a release yet. They show up above, ready to install, as soon as they do.</p>';
    const ul = document.createElement('ul');
    for (const t of soon) {
      const li = document.createElement('li');
      const a = document.createElement('a');
      a.href = t.repoUrl;
      a.textContent = t.name;
      const s = document.createElement('span');
      s.textContent = t.summary;
      li.append(a, s);
      ul.append(li);
    }
    section.append(ul);
    main.append(section);
  }

  document.getElementById('footer-text').textContent =
    `Versions and downloads come straight from each tool's latest GitHub release. Last checked ${new Date(catalog.generated).toLocaleString()}.`;

  // --- command builder -----------------------------------------------------------------------

  function names(tools) {
    return tools.map(t => t.name).join(', ');
  }

  function build() {
    const picked = [...selected].map(id => byId.get(id));
    if (via === 'ps') {
      if (!picked.length) {
        return { cmd: `irm ${site}/install.ps1 | iex`, note: 'Opens a menu to pick from. Or tick tools below to install them directly.' };
      }
      return {
        cmd: `& ([scriptblock]::Create((irm ${site}/install.ps1))) ${picked.map(t => t.id).join(' ')}`,
        note: `Installs ${names(picked)}. Afterwards, run gtools update to get new versions.`,
      };
    }
    if (via === 'winget') {
      const ok = picked.filter(t => t.winget);
      const missing = picked.filter(t => !t.winget);
      if (!picked.length) return { cmd: '', note: 'Tick tools below to get their winget command.' };
      if (!ok.length) return { cmd: '', note: `${names(missing)} ${missing.length === 1 ? "isn't" : "aren't"} in winget yet. Use the PowerShell tab for now.` };
      return {
        cmd: ok.map(t => `winget install -e --id ${t.wingetId}`).join('\n'),
        note: missing.length ? `Not in winget yet, so left out: ${names(missing)}. Use the PowerShell tab for those.` : '',
      };
    }
    // scoop
    const bucket = `scoop bucket add gtools https://github.com/${catalog.repo}`;
    const ok = picked.filter(t => t.scoop);
    const missing = picked.filter(t => !t.scoop);
    if (!picked.length) {
      const list = names(available.filter(t => t.scoop));
      return { cmd: bucket, note: `Adds the gtools bucket. Scoop gets the tools that need no installer: ${list}.` };
    }
    const lines = [bucket];
    if (ok.length) lines.push(`scoop install ${ok.map(t => `gtools/${t.id}`).join(' ')}`);
    let note = '';
    if (missing.length) note = `${names(missing)} ${missing.length === 1 ? 'needs' : 'need'} an installer, so ${missing.length === 1 ? "it isn't" : "they aren't"} in Scoop. Use the PowerShell tab for ${missing.length === 1 ? 'it' : 'those'}.`;
    return { cmd: ok.length ? lines.join('\n') : '', note };
  }

  function render(changed) {
    const { cmd, note } = build();
    codeEl.textContent = cmd || ' ';
    noteEl.textContent = note;
    copyBtn.disabled = !cmd;
    copyBtn.textContent = 'Copy';
    if (changed && cmd) {
      preEl.classList.remove('flash');
      void preEl.offsetWidth;
      preEl.classList.add('flash');
    }
    const hash = [...selected].join(',');
    history.replaceState(null, '', hash ? `#${hash}` : location.pathname + location.search);
  }

  tabs.forEach(tab => tab.addEventListener('click', () => {
    via = tab.dataset.via;
    tabs.forEach(t => t.setAttribute('aria-selected', String(t === tab)));
    render(true);
  }));

  tabs.forEach((tab, i) => tab.addEventListener('keydown', e => {
    if (e.key !== 'ArrowRight' && e.key !== 'ArrowLeft') return;
    const next = tabs[(i + (e.key === 'ArrowRight' ? 1 : tabs.length - 1)) % tabs.length];
    next.focus();
    next.click();
  }));

  copyBtn.addEventListener('click', async () => {
    try {
      await navigator.clipboard.writeText(codeEl.textContent);
      copyBtn.textContent = 'Copied';
    } catch {
      const range = document.createRange();
      range.selectNodeContents(codeEl);
      getSelection().removeAllRanges();
      getSelection().addRange(range);
      copyBtn.textContent = 'Press Ctrl+C';
    }
  });

  render(false);
})();
