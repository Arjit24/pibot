// Runs inside Pibot's page before the page's own code.
// 1. It replaces the browser's speech with the voices on this iPhone.
// 2. It offers the page what the phone can do: pibotApp.ask('camera.read') and so on.
// The app puts `window.__pibotSetup` in front of this.
(function () {
  'use strict';

  var setup = window.__pibotSetup || {};
  delete window.__pibotSetup;

  var speaker = setup.speaker || 'phone'; // 'phone' or 'pi'
  var voices = [];
  var queue = [];
  var nextId = 1;
  var paused = false;
  var listeners = {};
  var START_LIMIT = 12000; // a big voice can be slow to load the first time

  function send(message) {
    window.webkit.messageHandlers.pibot.postMessage(message);
  }

  function setVoices(list) {
    voices = (list || []).map(function (v) {
      return Object.freeze({
        voiceURI: v.id, name: v.name, lang: v.lang, localService: true, default: !!v.chosen
      });
    });
  }

  function fire(utterance, type, error) {
    var event = new Event(type);
    event.utterance = utterance;
    event.charIndex = 0;
    event.elapsedTime = 0;
    event.name = '';
    if (error) event.error = error;
    var handler = utterance['on' + type];
    if (typeof handler === 'function') {
      try { handler.call(utterance, event); } catch (e) { setTimeout(function () { throw e; }); }
    }
    utterance.dispatchEvent(event);
  }

  function find(id) {
    for (var i = 0; i < queue.length; i++) if (queue[i].id === id) return i;
    return -1;
  }

  function watch() {
    var job = queue[0];
    if (!job || job.started || job.timer || paused) return;
    // If the voice never starts, say so. Otherwise a story would wait forever.
    job.timer = setTimeout(function () { finish(job.id, 'error', 'synthesis-failed', true); }, START_LIMIT);
  }

  function finish(id, type, error, tellApp) {
    var at = find(id);
    if (at < 0) return;
    var job = queue.splice(at, 1)[0];
    clearTimeout(job.timer);
    if (tellApp) send({ type: 'skip', id: id });
    fire(job.utterance, type, error);
    watch();
  }

  class PibotUtterance extends EventTarget {
    constructor(text) {
      super();
      this.text = text === undefined ? '' : String(text);
      this.lang = '';
      this.voice = null;
      this.volume = 1;
      this.rate = 1;
      this.pitch = 1;
      this.onstart = this.onend = this.onerror = null;
      this.onpause = this.onresume = this.onmark = this.onboundary = null;
    }
  }

  class PibotSynthesis extends EventTarget {
    constructor() { super(); this.onvoiceschanged = null; }
    get speaking() { return queue.length > 0; }
    get pending() { return queue.length > 1; }
    get paused() { return paused; }
    getVoices() { return voices.slice(); }

    speak(utterance) {
      if (!(utterance instanceof PibotUtterance)) throw new TypeError('Not an utterance');
      if (!utterance.text.trim()) { // the page "speaks" a blank to unlock sound in Safari
        setTimeout(function () { fire(utterance, 'start'); fire(utterance, 'end'); });
        return;
      }
      var job = { id: nextId++, utterance: utterance, started: false, timer: 0 };
      queue.push(job);
      send({
        type: 'speak',
        id: job.id,
        text: utterance.text,
        lang: utterance.lang || document.documentElement.lang || 'en-US',
        voice: utterance.voice ? utterance.voice.voiceURI : '',
        rate: Number(utterance.rate),
        pitch: Number(utterance.pitch),
        volume: Number(utterance.volume)
      });
      watch();
    }

    cancel() {
      var old = queue;
      queue = [];
      paused = false;
      if (old.length) send({ type: 'stop' });
      old.forEach(function (job) {
        clearTimeout(job.timer);
        setTimeout(function () { fire(job.utterance, 'error', job.started ? 'interrupted' : 'canceled'); });
      });
    }

    pause() {
      if (paused) return;
      paused = true;
      if (queue[0]) { clearTimeout(queue[0].timer); queue[0].timer = 0; }
      send({ type: 'pause' });
    }

    resume() {
      if (!paused) return;
      paused = false;
      send({ type: 'resume' });
      watch();
    }
  }

  var synthesis = new PibotSynthesis();
  setVoices(setup.voices);

  Object.defineProperty(window, 'speechSynthesis', { value: synthesis, configurable: true });
  Object.defineProperty(window, 'SpeechSynthesisUtterance', { value: PibotUtterance, configurable: true, writable: true });

  // With a voice on this phone chosen, don't ask the Pi to make sound. The page
  // already falls back to the phone's voice when this request fails.
  var realFetch = window.fetch;
  window.fetch = function (input, init) {
    if (speaker === 'phone') {
      var isRequest = input instanceof Request;
      var url = new URL(isRequest ? input.url : String(input), location.href);
      var method = ((init && init.method) || (isRequest && input.method) || 'GET').toUpperCase();
      if (method === 'POST' && url.origin === location.origin && url.pathname === '/voice') {
        return Promise.reject(new TypeError('Speaking with a voice on this phone'));
      }
    }
    return realFetch.apply(window, arguments);
  };

  Object.defineProperty(window, 'pibotApp', {
    value: Object.freeze({
      version: 2,
      can: Object.freeze(setup.can || {}),
      settings: function () { send({ type: 'settings' }); },

      // Ask the phone to do something. Gives a promise; it fails with { error: 'plain words' }.
      ask: function (type, details) {
        return window.webkit.messageHandlers.pibotAsk
          .postMessage({ type: type, details: details || {} })
          .then(function (answer) { return answer || {}; }, function (e) {
            throw { error: String((e && e.message) || e || '') };
          });
      },

      // Hear about things that happen by themselves: 'listen', 'alarm', 'sound', 'face', 'file', 'loud', 'stopped'.
      on: function (name, listener) { listeners[name] = listener; },
      fire: function (name, details) {
        if (typeof listeners[name] === 'function') listeners[name](details || {});
      },

      event: function (id, type) {
        var at = find(id);
        if (at < 0) return;
        if (type === 'start') {
          var job = queue[at];
          clearTimeout(job.timer);
          job.timer = 0;
          if (!job.started) { job.started = true; fire(job.utterance, 'start'); }
        } else if (type === 'end') {
          finish(id, 'end');
        } else {
          finish(id, 'error', 'synthesis-failed');
        }
      },
      update: function (next) {
        speaker = next.speaker;
        setVoices(next.voices);
        var event = new Event('voiceschanged');
        if (typeof synthesis.onvoiceschanged === 'function') synthesis.onvoiceschanged(event);
        synthesis.dispatchEvent(event);
      }
    })
  });
})();
