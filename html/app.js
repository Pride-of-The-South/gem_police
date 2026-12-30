const hudEl      = document.getElementById('wanted-hud');
const starsRow   = document.getElementById('stars-row');
const stateLabel = document.getElementById('state-label');
const badges     = document.querySelectorAll('.ev-badge');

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
    if (!msg || msg.action !== 'wanted') return;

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
