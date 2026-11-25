// Exercise the first lazily compiled ordinary function before installing any handlers.
function firstOrdinaryCall(value) {
    return value + 1;
}
if (firstOrdinaryCall(41) !== 42)
    throw new Error('First ordinary JavaScript call returned an unexpected value');

document.documentElement.dataset.interactionStarted = 'true';
const log = document.querySelector('#log');
let sequence = 0;

function record(message) {
    log.textContent += `${++sequence}. ${message}\n`;
}

function exposeState(state) {
    location.hash = state;
}

const cssToggle = document.querySelector('#css-toggle');
cssToggle.addEventListener('change', () => {
    document.querySelector('#css-state').textContent = cssToggle.checked ? 'checked' : 'unchecked';
    record(`checkbox change: ${cssToggle.checked}`);
    exposeState(cssToggle.checked ? 'checkbox-checked' : 'checkbox-unchecked');
});

const jsButton = document.querySelector('#js-button');
for (const name of ['pointerdown', 'mousedown', 'pointerup', 'mouseup', 'click'])
    jsButton.addEventListener(name, event => record(`${name}, trusted=${event.isTrusted}`));
jsButton.addEventListener('click', () => {
    const state = document.querySelector('#js-state');
    state.textContent = 'click and repaint worked';
    state.classList.toggle('active');
    exposeState('click-worked');
});

const input = document.querySelector('#test-input');
for (const name of ['keydown', 'keypress', 'beforeinput', 'input', 'keyup'])
    input.addEventListener(name, event => record(`${name}: key=${event.key || ''}, code=${event.code || ''}, inputType=${event.inputType || ''}`));
document.querySelector('#test-form').addEventListener('submit', event => {
    event.preventDefault();
    record(`submit: q=${input.value}`);
    input.style.background = '#58d68d';
    exposeState('form-submitted');
});

document.querySelector('#webgl-button').addEventListener('click', () => {
    const canvas = document.querySelector('#webgl-canvas');
    const state = document.querySelector('#webgl-state');
    record('requesting WebGL 1 context');
    const gl = canvas.getContext('webgl');
    if (!gl) {
        state.textContent = 'getContext returned null';
        record('WebGL 1 context unavailable');
        exposeState('webgl-context-null');
        return;
    }
    gl.clearColor(0.1, 0.8, 0.25, 1.0);
    gl.clear(gl.COLOR_BUFFER_BIT);
    const error = gl.getError();
    state.textContent = `Context created; clear error=${error}. Canvas should be green.`;
    record(`WebGL 1 clear completed; error=${error}`);
    exposeState(`webgl-created-error-${error}`);
});

record('script initialized');
document.documentElement.dataset.interactionInitialized = 'true';
exposeState('script-initialized');
