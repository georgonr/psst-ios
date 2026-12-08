// PSST (R-2701-IOS A, D): the script injected at document start into the hidden Element Call page of the
// walkie-talkie. It changes nothing Element Call does; it only watches and helps:
//   - wraps RTCPeerConnection (a Proxy: statics and `instanceof` unchanged) to keep the peer connections, and every
//     second posts their getStats() digest to the app (`psstPTTStats`): microphone level / bytes / packets sent,
//     per remote audio stream level / bytes / packets / concealed samples, connection and ICE states, how many
//     senders / receivers carry an encoded transform (LiveKit E2EE) — and the microphone track's state;
//   - wraps getUserMedia to remember the microphone tracks Element Call (LiveKit) gets, so a transmission can be
//     recorded from the very same track (MediaRecorder, `audio/mp4`) and handed to the app (`psstPTTRecording`);
//   - counts the RTCRtpScriptTransform objects LiveKit creates (encode = sending, decode = receiving) and the
//     Element Call log lines about media keys and encryption errors (console, before its logger binds it);
//   - keeps the AudioContexts the page creates, so `resumeAudio()` can resume them and restart paused <audio>
//     elements after the PushToTalk framework activated the audio session.
// Everything stays in the page and goes only to the app over the two script message handlers.
import Foundation

public enum PsstPTTPageScript {
    public static let statsHandler = "psstPTTStats"
    public static let recordingHandler = "psstPTTRecording"

    public static func startRecording(id: Int) -> String {
        "(function(){var p=window.__psstPTT;return p?p.startRecording(\(id)):'no-script';})()"
    }

    public static func stopRecording(id: Int) -> String {
        "(function(){var p=window.__psstPTT;return p?p.stopRecording(\(id)):'no-script';})()"
    }

    /// Resumes suspended / interrupted AudioContexts and paused remote <audio> elements; evaluates to their count.
    public static let resumeAudio = "(function(){var p=window.__psstPTT;return p?p.resumeAudio():-1;})()"

    public static let source = #"""
    (function () {
      if (window.__psstPTT) { return; }
      var P = window.__psstPTT = {
        pcs: [], contexts: [], micTracks: [], encode: 0, decode: 0, otherTransforms: 0,
        keyLogs: 0, keyParticipants: {}, e2eeErrors: 0, lastE2eeError: null,
        gumCalls: 0, gumErrors: 0, lastGumError: null,
        recorder: null, recId: null, recStart: 0, pendingRecId: null, recError: null
      };
      function post(name, body) {
        try { window.webkit.messageHandlers[name].postMessage(body); } catch (e) {}
      }
      function wrapConstructor(name, onCreate) {
        var Original = window[name];
        if (!Original || typeof Proxy !== 'function') { return; }
        try {
          window[name] = new Proxy(Original, {
            construct: function (target, args, newTarget) {
              var created = Reflect.construct(target, args, newTarget);
              try { onCreate(created, args); } catch (e) {}
              return created;
            }
          });
        } catch (e) {}
      }
      wrapConstructor('RTCPeerConnection', function (pc) { P.pcs.push(pc); });
      wrapConstructor('AudioContext', function (ctx) { P.contexts.push(ctx); });
      wrapConstructor('webkitAudioContext', function (ctx) { P.contexts.push(ctx); });
      wrapConstructor('RTCRtpScriptTransform', function (t, args) {
        var kind = args && args[1] && args[1].kind;
        if (kind === 'encode') { P.encode++; } else if (kind === 'decode') { P.decode++; } else { P.otherTransforms++; }
      });

      // Element Call's own log lines about media keys and encryption errors.
      ['log', 'debug', 'info', 'warn', 'error'].forEach(function (level) {
        var original = console[level];
        if (typeof original !== 'function') { return; }
        console[level] = function () {
          try {
            var text = Array.prototype.map.call(arguments, function (a) {
              try { return typeof a === 'string' ? a : (a && a.message) ? String(a.message) : String(a); } catch (e) { return ''; }
            }).join(' ');
            var key = /Sent new key to livekit participantId=(\S+) encryptionKeyIndex=(\d+)/.exec(text);
            if (key) { P.keyLogs++; P.keyParticipants[key[1]] = Number(key[2]); }
            if ((level === 'warn' || level === 'error') && /(decrypt|encrypt|e2ee|key provider|missing key)/i.test(text)) {
              P.e2eeErrors++; P.lastE2eeError = text.slice(0, 160);
            }
          } catch (e) {}
          return original.apply(console, arguments);
        };
      });

      // The microphone tracks Element Call gets (the recording uses the same track: no second capture).
      var md = navigator.mediaDevices;
      if (md && typeof md.getUserMedia === 'function') {
        var getUserMedia = md.getUserMedia.bind(md);
        md.getUserMedia = function (constraints) {
          P.gumCalls++;
          return getUserMedia(constraints).then(function (stream) {
            stream.getAudioTracks().forEach(function (track) {
              P.micTracks.push(track);
              if (P.pendingRecId !== null) { var id = P.pendingRecId; P.pendingRecId = null; startWith(track, id); }
            });
            return stream;
          }, function (error) {
            P.gumErrors++; P.lastGumError = String((error && error.name) || error);
            throw error;
          });
        };
      }

      function liveMicTrack() {
        for (var i = P.micTracks.length - 1; i >= 0; i--) {
          if (P.micTracks[i].readyState === 'live') { return P.micTracks[i]; }
        }
        return null;
      }

      function recordingMime() {
        if (!window.MediaRecorder || typeof MediaRecorder.isTypeSupported !== 'function') { return ''; }
        var types = ['audio/mp4', 'audio/mp4;codecs=mp4a.40.2', 'audio/aac'];
        for (var i = 0; i < types.length; i++) { if (MediaRecorder.isTypeSupported(types[i])) { return types[i]; } }
        return '';
      }

      function startWith(track, id) {
        if (!window.MediaRecorder) { post('psstPTTRecording', JSON.stringify({ id: id, error: 'no MediaRecorder' })); return; }
        var mime = recordingMime();
        var recorder;
        try {
          var options = { audioBitsPerSecond: 64000 };
          if (mime) { options.mimeType = mime; }
          recorder = new MediaRecorder(new MediaStream([track]), options);
        } catch (e) {
          post('psstPTTRecording', JSON.stringify({ id: id, error: 'MediaRecorder: ' + String((e && e.name) || e) }));
          return;
        }
        var chunks = [];
        var started = Date.now();
        recorder.ondataavailable = function (event) { if (event.data && event.data.size) { chunks.push(event.data); } };
        recorder.onerror = function (event) { P.recError = String((event && event.error && event.error.name) || 'error'); };
        recorder.onstop = function () {
          var type = recorder.mimeType || mime || 'audio/mp4';
          var blob = new Blob(chunks, { type: type });
          var duration = (Date.now() - started) / 1000;
          if (!blob.size) { post('psstPTTRecording', JSON.stringify({ id: id, error: 'empty', duration: duration })); return; }
          var reader = new FileReader();
          reader.onload = function () {
            var url = String(reader.result || '');
            post('psstPTTRecording', JSON.stringify({ id: id, mime: type, duration: duration, data: url.slice(url.indexOf(',') + 1) }));
          };
          reader.onerror = function () { post('psstPTTRecording', JSON.stringify({ id: id, error: 'read' })); };
          reader.readAsDataURL(blob);
        };
        try { recorder.start(); } catch (e) {
          post('psstPTTRecording', JSON.stringify({ id: id, error: 'start: ' + String((e && e.name) || e) }));
          return;
        }
        P.recorder = recorder; P.recId = id; P.recStart = started;
      }

      P.startRecording = function (id) {
        try { if (P.recorder && P.recorder.state !== 'inactive') { P.recorder.stop(); } } catch (e) {}
        P.recorder = null; P.recId = null;
        var track = liveMicTrack();
        if (!track) { P.pendingRecId = id; return 'pending'; } // the microphone is acquired at the first unmute
        startWith(track, id);
        return 'started';
      };

      P.stopRecording = function (id) {
        if (P.pendingRecId === id) {
          P.pendingRecId = null;
          post('psstPTTRecording', JSON.stringify({ id: id, error: 'no microphone track' }));
          return 'no-track';
        }
        if (P.recorder && P.recId === id && P.recorder.state !== 'inactive') {
          try { P.recorder.stop(); } catch (e) { return 'stop-failed'; }
          return 'stopping';
        }
        return 'not-recording';
      };

      P.resumeAudio = function () {
        var count = 0;
        P.contexts.forEach(function (ctx) {
          if (ctx.state !== 'running' && ctx.state !== 'closed') { count++; try { ctx.resume().catch(function () {}); } catch (e) {} }
        });
        Array.prototype.forEach.call(document.querySelectorAll('audio'), function (element) {
          if (element.srcObject && element.paused) { count++; try { element.play().catch(function () {}); } catch (e) {} }
        });
        return count;
      };

      function num(value) { return typeof value === 'number' && isFinite(value) ? value : null; }

      function collect() {
        P.pcs = P.pcs.filter(function (pc) { return pc.connectionState !== 'closed'; });
        var report = {
          t: Date.now(), visibility: document.visibilityState, pcs: [], out: [], inb: [], mic: [], audioElements: [],
          contexts: P.contexts.map(function (ctx) { return ctx.state; }),
          e2ee: { encode: P.encode, decode: P.decode, other: P.otherTransforms, keyLogs: P.keyLogs,
                  keyParticipants: Object.keys(P.keyParticipants).length, errors: P.e2eeErrors, lastError: P.lastE2eeError },
          gum: { calls: P.gumCalls, errors: P.gumErrors, lastError: P.lastGumError },
          recording: P.recorder ? P.recorder.state : (P.pendingRecId !== null ? 'pending' : 'none'), recError: P.recError
        };
        P.micTracks.forEach(function (track) {
          report.mic.push({ state: track.readyState, muted: track.muted, enabled: track.enabled });
        });
        Array.prototype.forEach.call(document.querySelectorAll('audio'), function (element) {
          var tracks = element.srcObject && element.srcObject.getAudioTracks ? element.srcObject.getAudioTracks() : [];
          report.audioElements.push({ paused: element.paused, muted: element.muted, tracks: tracks.length,
                                      live: tracks.filter(function (t) { return t.readyState === 'live' && !t.muted; }).length });
        });
        var pending = P.pcs.map(function (pc) {
          var entry = { state: pc.connectionState, ice: pc.iceConnectionState, senders: 0, encSenders: 0, receivers: 0, decReceivers: 0, rtt: null };
          try {
            pc.getSenders().forEach(function (s) { if (s.track && s.track.kind === 'audio') { entry.senders++; if (s.transform) { entry.encSenders++; } } });
            pc.getReceivers().forEach(function (r) { if (r.track && r.track.kind === 'audio') { entry.receivers++; if (r.transform) { entry.decReceivers++; } } });
          } catch (e) {}
          report.pcs.push(entry);
          return pc.getStats().then(function (stats) {
            stats.forEach(function (r) {
              var kind = r.kind || r.mediaType;
              if (r.type === 'media-source' && kind === 'audio') {
                report.out.push({ source: true, level: num(r.audioLevel), energy: num(r.totalAudioEnergy) });
              } else if (r.type === 'outbound-rtp' && kind === 'audio') {
                report.out.push({ bytes: num(r.bytesSent), packets: num(r.packetsSent) });
              } else if (r.type === 'inbound-rtp' && kind === 'audio') {
                report.inb.push({ id: String(r.trackIdentifier || r.id || ''), level: num(r.audioLevel), energy: num(r.totalAudioEnergy),
                                  bytes: num(r.bytesReceived), packets: num(r.packetsReceived), lost: num(r.packetsLost),
                                  concealed: num(r.concealedSamples), samples: num(r.totalSamplesReceived) });
              } else if (r.type === 'candidate-pair' && r.nominated && r.state === 'succeeded') {
                entry.rtt = num(r.currentRoundTripTime);
              }
            });
          }).catch(function () {});
        });
        Promise.all(pending).then(function () { post('psstPTTStats', JSON.stringify(report)); });
      }
      setInterval(collect, 1000);
    })();
    """#
}
