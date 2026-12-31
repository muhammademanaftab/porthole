window.LivekitClient = (() => {
  const RoomEvent = Object.freeze({
    DataReceived: 'dataReceived', AudioPlaybackStatusChanged: 'audioPlaybackChanged', Reconnecting: 'reconnecting', Reconnected: 'reconnected',
    ParticipantConnected: 'participantConnected', ParticipantDisconnected: 'participantDisconnected', TrackPublished: 'trackPublished',
    TrackUnpublished: 'trackUnpublished', TrackSubscribed: 'trackSubscribed', TrackUnsubscribed: 'trackUnsubscribed', Disconnected: 'disconnected',
  });
  const TITLE_BAR = 36;
  const THUMB_WIDTH = 480;

  function canvasOf(width, height) {
    const canvas = document.createElement('canvas');
    canvas.width = width;
    canvas.height = height;
    return canvas;
  }

  const hue = (w) => (w.id * 67) % 360;

  function paintButtons(ctx, w) {
    ctx.font = '14px system-ui';
    for (const b of w.buttons) {
      ctx.fillStyle = w.menu ? '#ececf0' : '#fff';
      ctx.fillRect(b.x, b.y, b.w, b.h);
      ctx.fillStyle = '#1d1d1f';
      ctx.fillText(b.label, b.x + 12, b.y + b.h / 2 + 5);
    }
  }

  function paintDialog(ctx, w, input) {
    ctx.fillStyle = '#ececf0';
    ctx.fillRect(0, 0, w.w, w.h);
    paintButtons(ctx, w);
    if (w.menu) return;
    ctx.fillText(w.text, 24, 48);
    ctx.fillText(input.text || 'Type here, or press Return or Esc to close it.', 24, 76);
  }

  function paintWindow(ctx, w, input, now) {
    ctx.fillStyle = `hsl(${hue(w)} 45% 94%)`;
    ctx.fillRect(0, 0, w.w, w.h);
    ctx.fillStyle = `hsl(${hue(w)} 35% 82%)`;
    ctx.fillRect(0, 0, w.w, TITLE_BAR);
    ['#ff5f57', '#febc2e', '#28c840'].forEach((color, i) => {
      ctx.fillStyle = color;
      ctx.beginPath();
      ctx.arc(20 + i * 20, TITLE_BAR / 2, 6, 0, 2 * Math.PI);
      ctx.fill();
    });
    ctx.fillStyle = '#1d1d1f';
    ctx.font = '600 15px system-ui';
    ctx.fillText(w.title || w.app, 90, 23);
    ctx.font = '15px system-ui';
    ctx.fillText(`${w.app}, ${w.w} by ${w.h}, ${new Date(now).toLocaleTimeString()}`, 24, 72);
    ctx.fillText(input.text || 'Type or click in this window. Right-click for a menu.', 24, 100);
    paintButtons(ctx, w);
    ctx.fillStyle = `hsl(${hue(w)} 70% 50%)`;
    ctx.beginPath();
    ctx.arc(w.w / 2 + Math.cos(now / 700) * w.w / 4, w.h * 0.65, 24, 0, 2 * Math.PI);
    ctx.fill();
    if (!input.at) return;
    ctx.strokeStyle = '#ff453a';
    ctx.lineWidth = 2;
    ctx.beginPath();
    ctx.arc(input.at.x * w.w, input.at.y * w.h, 9, 0, 2 * Math.PI);
    ctx.stroke();
  }

  async function paintThumb(w) {
    const canvas = canvasOf(THUMB_WIDTH, Math.round(THUMB_WIDTH * w.h / w.w));
    const ctx = canvas.getContext('2d');
    ctx.scale(canvas.width / w.w, canvas.height / w.h);
    paintWindow(ctx, w, {}, Date.now());
    return new Promise(resolve => canvas.toBlob(resolve, 'image/jpeg'));
  }

  async function paintIcon(w) {
    const canvas = canvasOf(64, 64);
    const ctx = canvas.getContext('2d');
    ctx.fillStyle = `hsl(${hue(w)} 60% 50%)`;
    ctx.beginPath();
    ctx.roundRect(4, 4, 56, 56, 13);
    ctx.fill();
    ctx.fillStyle = '#fff';
    ctx.font = '600 32px system-ui';
    ctx.textAlign = 'center';
    ctx.fillText(w.app[0], 32, 43);
    return new Promise(resolve => canvas.toBlob(resolve, 'image/png'));
  }

  function createPublication(room, first) {
    let window = first, track = null, timer = null;
    const input = {};
    const publication = {
      trackName: `win-${window.id}`,
      setSubscribed() {
        if (track) return;
        const canvas = canvasOf(window.w, window.h);
        const paint = () => {
          if (canvas.width !== window.w || canvas.height !== window.h) Object.assign(canvas, { width: window.w, height: window.h });
          (window.text || window.menu ? paintDialog : paintWindow)(canvas.getContext('2d'), window, input, Date.now());
        };
        paint();
        timer = setInterval(paint, 33);
        const stream = canvas.captureStream(30);
        track = { kind: 'video', attach(element) { element.srcObject = stream; return element; } };
        room.emit(RoomEvent.TrackSubscribed, track, publication, room.host);
      },
    };
    return {
      publication,
      sized(next) { window = next; },
      noticed(m) {
        if (m.t === 'mouse') input.at = { x: m.x, y: m.y };
        if (m.t === 'key' && m.down) input.text = `Last key: ${m.s || `code ${m.code}`}`;
        if (m.t === 'text') input.text = `Last text: ${m.s}`;
      },
      end() {
        clearInterval(timer);
        if (track) room.emit(RoomEvent.TrackUnsubscribed, track, publication, room.host);
      },
    };
  }

  class Room {
    constructor() {
      this.state = 'disconnected';
      this.canPlaybackAudio = true;
      this.host = { identity: 'host', sid: 'PA_fake', trackPublications: new Map() };
      this.remoteParticipants = new Map();
      this.listeners = new Map();
      this.imageHandlers = new Map();
      this.windows = new Map();
      this.sending = Promise.resolve();
      this.localParticipant = {
        publishData: (data) => {
          const message = JSON.parse(new TextDecoder().decode(data));
          if (this.windows.has(message.win)) this.windows.get(message.win).noticed(message);
          return this.post({ message });
        },
        sendText: (clipboard) => this.post({ clipboard }),
      };
    }

    on(event, listener) { this.listeners.set(event, [...(this.listeners.get(event) || []), listener]); }
    emit(event, ...args) { for (const listener of this.listeners.get(event) || []) listener(...args); }
    registerByteStreamHandler(topic, handler) { this.imageHandlers.set(topic, handler); }
    registerTextStreamHandler() {}
    async startAudio() {}

    post(body) {
      this.sending = this.sending.then(() => fetch(this.address, { method: 'POST', body: JSON.stringify(body) })).catch(() => {});
      return this.sending;
    }

    async connect(url, token) {
      this.address = `${url.replace(/^ws/, 'http')}/fake/room?token=${encodeURIComponent(token)}`;
      const reply = await fetch(this.address);
      if (!reply.ok) throw new Error(`The fake Mac answered HTTP ${reply.status}`);
      this.state = 'connected';
      this.remoteParticipants.set('host', this.host);
      this.listen(reply.body.getReader()).catch(() => {}).then(() => this.ended());
    }

    async listen(reader) {
      const decoder = new TextDecoder();
      let waiting = '';
      for (;;) {
        const { done, value } = await reader.read();
        if (done) return;
        const lines = (waiting + decoder.decode(value, { stream: true })).split('\n');
        waiting = lines.pop();
        for (const line of lines) await this.take(JSON.parse(line));
      }
    }

    async take({ kind, message, window, topic }) {
      if (kind === 'message') this.emit(RoomEvent.DataReceived, new TextEncoder().encode(JSON.stringify(message)), this.host, 0, 'porthole');
      else if (kind === 'track') {
        const shown = createPublication(this, window);
        this.windows.set(window.id, shown);
        this.host.trackPublications.set(shown.publication.trackName, shown.publication);
        this.emit(RoomEvent.TrackPublished, shown.publication, this.host);
      } else if (kind === 'untrack') {
        const shown = this.windows.get(window.id);
        this.windows.delete(window.id);
        this.host.trackPublications.delete(shown.publication.trackName);
        shown.end();
        this.emit(RoomEvent.TrackUnpublished, shown.publication, this.host);
      } else if (kind === 'size') this.windows.get(window.id).sized(window);
      else if (kind === 'image') {
        const image = await (topic === 'porthole-icon' ? paintIcon : paintThumb)(window);
        const bytes = new Uint8Array(await image.arrayBuffer());
        this.imageHandlers.get(topic)({ info: { attributes: { win: String(window.id) } }, readAll: async () => [bytes] }, { identity: 'host' });
      }
    }

    ended() {
      for (const shown of this.windows.values()) shown.end();
      this.state = 'disconnected';
      this.emit(RoomEvent.Disconnected, 0);
    }
  }

  return { Room, RoomEvent };
})();
