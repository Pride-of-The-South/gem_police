const hudEl         = document.getElementById('wanted-hud');
const starsRow      = document.getElementById('stars-row');
const stateLabel    = document.getElementById('state-label');
const badges        = document.querySelectorAll('.ev-badge');
const bustedOverlay = document.getElementById('busted-overlay');
const bustedKicker  = document.getElementById('busted-kicker');
const bustedStation = document.getElementById('busted-station');

let audioCtx = null;

function ensureAudio() {
    if (!audioCtx) {
        const AC = window.AudioContext || window.webkitAudioContext;
        if (AC) audioCtx = new AC();
    }
    if (audioCtx && audioCtx.state === 'suspended') {
        audioCtx.resume().catch(() => {});
    }
    return audioCtx;
}

function playCuffsSfx() {
    const ctx = ensureAudio();
    if (!ctx) return;
    const now = ctx.currentTime;

    // Two crisp metallic steel handcuff ratchet clicks
    const clicks = [0.0, 0.095, 0.14, 0.26, 0.305];
    clicks.forEach((offset, idx) => {
        const t = now + offset;
        const osc = ctx.createOscillator();
        const g = ctx.createGain();
        const hp = ctx.createBiquadFilter();
        hp.type = 'highpass';
        hp.frequency.value = 1800;

        osc.type = 'triangle';
        osc.frequency.setValueAtTime(idx % 2 === 0 ? 3150 : 2550, t);
        osc.frequency.exponentialRampToValueAtTime(980, t + 0.045);

        g.gain.setValueAtTime(0.0001, t);
        g.gain.linearRampToValueAtTime(0.14, t + 0.006);
        g.gain.exponentialRampToValueAtTime(0.0001, t + 0.055);

        osc.connect(hp);
        hp.connect(g);
        g.connect(ctx.destination);
        osc.start(t);
        osc.stop(t + 0.065);
    });
}

function playBustedSting() {
    const ctx = ensureAudio();
    if (!ctx) return;
    const now = ctx.currentTime;

    // Deep cinematic sub-bass impact + somber minor chord swell (GTA V/VI style)
    const sub = ctx.createOscillator();
    const subGain = ctx.createGain();
    sub.type = 'sine';
    sub.frequency.setValueAtTime(118, now);
    sub.frequency.exponentialRampToValueAtTime(38, now + 1.45);
    subGain.gain.setValueAtTime(0.0001, now);
    subGain.gain.linearRampToValueAtTime(0.32, now + 0.035);
    subGain.gain.exponentialRampToValueAtTime(0.0001, now + 2.1);
    sub.connect(subGain);
    subGain.connect(ctx.destination);
    sub.start(now);
    sub.stop(now + 2.2);

    const chord = [130.81, 155.56, 196.0, 233.08]; // C minor 7 low dark pad
    const lp = ctx.createBiquadFilter();
    lp.type = 'lowpass';
    lp.frequency.setValueAtTime(950, now);
    lp.frequency.exponentialRampToValueAtTime(240, now + 2.6);
    lp.connect(ctx.destination);

    chord.forEach((freq) => {
        const o = ctx.createOscillator();
        const g = ctx.createGain();
        o.type = 'sawtooth';
        o.frequency.setValueAtTime(freq, now);
        g.gain.setValueAtTime(0.0001, now);
        g.gain.linearRampToValueAtTime(0.042, now + 0.12);
        g.gain.exponentialRampToValueAtTime(0.0001, now + 2.7);
        o.connect(g);
        g.connect(lp);
        o.start(now);
        o.stop(now + 2.8);
    });
}

const STATE_CLASSES = [
    'state-responding',
    'state-unknown',
    'state-pursuit',
    'state-lost',
    'state-heat',
    'state-heat_unknown',
];

const STATE_TEXT = {
    responding:   'COPS RESPONDING',
    unknown:      'SUSPECT UNKNOWN',
    pursuit:      'IN PURSUIT',
    lost:         'VISUAL LOST',
    heat:         'HEAT',
    heat_unknown: 'HEAT • SUSPECT UNKNOWN',
};

const STAR_POINTS = '12,2 14.9,8.4 22,9.2 16.8,14 18.2,21 12,17.5 5.8,21 7.2,14 2,9.2 9.1,8.4';

let renderedStarCount = 0;

function renderStars(count) {
    const clamped = Math.max(0, Math.min(5, Math.floor(count || 0)));
    if (clamped === renderedStarCount) return;
    renderedStarCount = clamped;
    starsRow.innerHTML = '';
    for (let i = 0; i < clamped; i++) {
        const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
        svg.setAttribute('viewBox', '0 0 24 24');
        svg.setAttribute('class', 'star-svg');
        const poly = document.createElementNS('http://www.w3.org/2000/svg', 'polygon');
        poly.setAttribute('points', STAR_POINTS);
        poly.setAttribute('class', 'star-poly');
        svg.appendChild(poly);
        starsRow.appendChild(svg);
    }
}

window.addEventListener('message', (event) => {
    const msg = event.data;
    if (!msg) return;

    if (msg.action === 'busted_sfx') {
        if (msg.name === 'cuffs') playCuffsSfx();
        else if (msg.name === 'busted') playBustedSting();
        return;
    }

    if (msg.action === 'busted') {
        if (msg.show) {
            const stars = Math.max(1, Math.min(5, Math.floor(msg.stars || 1)));
            const station = String(msg.station || 'MISSION ROW PD').toUpperCase();
            if (bustedKicker) {
                bustedKicker.textContent = `${stars}★ WARRANT • DETAINED BY LAW ENFORCEMENT`;
            }
            if (bustedStation) {
                bustedStation.textContent = `TRANSPORTING TO ${station} FOR PROCESSING`;
            }
            if (bustedOverlay) {
                bustedOverlay.classList.add('visible');
            }
            playBustedSting();
        } else if (bustedOverlay) {
            bustedOverlay.classList.remove('visible');
        }
        return;
    }

    if (msg.action !== 'wanted') return;

    const stars = Math.max(0, Math.min(5, Math.floor(msg.stars || 0)));
    const state = msg.state || 'none';
    const ev    = msg.evidence || {};

    let anyEvidence = false;
    badges.forEach((b) => {
        const on = !!ev[b.dataset.key];
        b.classList.toggle('active', on);
        if (on) anyEvidence = true;
    });

    if (stars <= 0 && !anyEvidence) {
        hudEl.classList.remove('visible');
        renderStars(0);
        stateLabel.textContent = '';
        return;
    }

    STATE_CLASSES.forEach((cls) => hudEl.classList.remove(cls));
    if (STATE_TEXT[state]) {
        hudEl.classList.add('state-' + state);
        stateLabel.textContent = STATE_TEXT[state];
    } else {
        hudEl.classList.add('state-heat');
        stateLabel.textContent = anyEvidence ? 'HEAT' : '';
    }

    renderStars(stars);
    hudEl.classList.add('visible');
});
