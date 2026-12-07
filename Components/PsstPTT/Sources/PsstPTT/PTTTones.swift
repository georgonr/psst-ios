// PSST (R-2701 F): the short local tones. They are played inside the Element Call web view (Web Audio), in the same
// audio pipeline as the call, so the app never activates or reconfigures the audio session itself (which the
// PushToTalk framework owns while a channel is joined).
import Foundation

public enum PsstPTTTones {
    public struct Beep: Equatable, Sendable {
        public var frequency: Double
        public var duration: Double
        public var pause: Double
    }

    public static func beeps(_ tone: PsstPTTTone) -> [Beep] {
        switch tone {
        case .start:
            [Beep(frequency: 880, duration: 0.07, pause: 0.03), Beep(frequency: 1320, duration: 0.09, pause: 0)]
        case .end:
            [Beep(frequency: 1320, duration: 0.07, pause: 0.03), Beep(frequency: 880, duration: 0.09, pause: 0)]
        case .busy:
            [Beep(frequency: 425, duration: 0.09, pause: 0.06), Beep(frequency: 425, duration: 0.09, pause: 0.06),
             Beep(frequency: 425, duration: 0.09, pause: 0)]
        }
    }

    /// A self-contained script that plays the tone and evaluates to `true`.
    public static func javaScript(_ tone: PsstPTTTone) -> String {
        let steps = beeps(tone).map { "[\($0.frequency),\($0.duration),\($0.pause)]" }.joined(separator: ",")
        return """
        (function(){try{var C=window.AudioContext||window.webkitAudioContext;if(!C){return true;}\
        var c=window.__psstPTTAudio||(window.__psstPTTAudio=new C());if(c.state==="suspended"){c.resume();}\
        var t=c.currentTime+0.02;[\(steps)].forEach(function(b){var o=c.createOscillator(),g=c.createGain();\
        o.type="sine";o.frequency.value=b[0];g.gain.setValueAtTime(0.0001,t);g.gain.exponentialRampToValueAtTime(0.2,t+0.01);\
        g.gain.exponentialRampToValueAtTime(0.0001,t+b[1]);o.connect(g);g.connect(c.destination);o.start(t);o.stop(t+b[1]+0.01);\
        t+=b[1]+b[2];});}catch(e){}return true;})()
        """
    }
}
