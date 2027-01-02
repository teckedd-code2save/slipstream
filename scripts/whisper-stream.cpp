#include "whisper.h"
#include <algorithm>
#include <cmath>
#include <condition_variable>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

// A single model and an independent capture thread. Coalesce superseded partials,
// keep finals in order and never dispatch incomplete speech as a command.
struct Frame { uint32_t epoch; char kind; std::vector<float> pcm; };
std::mutex lock;
std::condition_variable ready;
std::deque<Frame> pending;
bool done = false;

void capture() {
    std::vector<float> pcm;
    uint32_t epoch = 0, header[2];
    int voiced = 0, silence = 0, sent = 0, quiet = 0;
    float floor = 0.00045f;
    while (std::fread(header, sizeof(header), 1, stdin) == 1) {
        if (epoch != header[0]) {
            epoch = header[0]; pcm.clear(); voiced = silence = sent = quiet = 0; floor = 0.00045f;
            std::lock_guard<std::mutex> guard(lock); pending.clear();
        }
        auto n = header[1];
        if (!n || n > 16000) break;
        std::vector<float> samples(n);
        if (std::fread(samples.data(), sizeof(float), n, stdin) != n) break;
        float power = 0;
        for (float x : samples) power += x*x;
        pcm.insert(pcm.end(), samples.begin(), samples.end());
        const float rms = std::sqrt(power / n);
        // Speech detection must never sit above the level the app itself
        // treats as speech (0.010 rms): a mic with a raised noise floor once
        // pushed this threshold past the user's speech and the recognizer
        // stayed idle forever while the meter visibly moved.
        const float threshold = std::max(0.0080f, floor * 2.2f);
        if (rms > threshold) { voiced += n; silence = 0; }
        else {
            silence += n;
            // Adapt only before a sustained turn and only to true quiet.
            // Raising the floor during a pause can hide the remainder of an
            // otherwise valid utterance; raising it toward speech level can
            // hide the whole turn.
            if (voiced < 2400 && rms < 0.0100f) floor += (rms - floor) * 0.08f;
        }
        if (voiced < 2400 && silence >= 16000) {
            voiced = sent = 0;
            if (pcm.size() > 4800) pcm.erase(pcm.begin(), pcm.end()-4800);
        }
        if (pcm.size() > 24*16000) {
            // Bound memory without erasing the turn. Duration alone is not an
            // end-of-speech signal and must never discard a valid utterance.
            pcm.erase(pcm.begin(), pcm.end()-24000);
            sent = 0;
        }
        if (voiced < 2400) {
            // Nothing to transcribe yet. Emit a keepalive once per second so
            // the app can tell "alive, voice detector quiet" apart from a
            // wedged pipe, and surface which stage is failing.
            quiet += n;
            if (quiet >= 16000) {
                quiet = 0;
                {
                    std::lock_guard<std::mutex> guard(lock);
                    int idle = 0;
                    for (auto &f : pending) if (f.kind == 'h') idle++;
                    // Keepalives pile up only when the decoder stopped
                    // draining the queue: fail closed instead of masking a
                    // wedged worker behind a lively heartbeat stream.
                    if (idle >= 3) std::exit(8);
                    pending.push_back({epoch, 'h', {}});
                }
                ready.notify_one();
            }
            continue;
        }
        // A slightly longer hangover avoids cutting off commands at natural
        // pauses while still bounding the time before a final transcription.
        bool final = silence >= 19200;
        int newSamples = int(pcm.size()) - sent;
        bool extend = !final && pcm.size() >= 16*16000 && newSamples >= 16000;
        if (!final && newSamples < (extend ? 16000 : 11200)) continue;
        {
            std::lock_guard<std::mutex> guard(lock);
            if (!pending.empty() && pending.back().kind == 'P') pending.pop_back();
            if (pending.size() >= 6) std::exit(8); // Fail closed on extreme decode lag.
            pending.push_back({epoch, final ? 'F' : extend ? 'C' : 'P', pcm});
        }
        ready.notify_one();
        sent = int(pcm.size());
        if (final) { pcm.clear(); voiced = silence = sent = quiet = 0; }
    }
    { std::lock_guard<std::mutex> guard(lock); done = true; }
    ready.notify_one();
}

int main(int argc, char **argv) {
    if (argc == 2 && std::string(argv[1]) == "--help") { puts("slipstream-whisper model"); return 0; }
    if (argc != 2 && argc != 3) return 2;
    auto *ctx = whisper_init_from_file_with_params(argv[1], whisper_context_default_params());
    if (!ctx) return 3;
    auto p = whisper_full_default_params(WHISPER_SAMPLING_BEAM_SEARCH);
    p.beam_search.beam_size = 3;
    p.greedy.best_of = 1;
    p.n_threads = std::max(1u, std::min(4u, std::thread::hardware_concurrency()));
    p.print_realtime = p.print_progress = p.print_timestamps = p.print_special = false;
    p.no_context = p.no_timestamps = p.suppress_nst = true;
    p.temperature_inc = 0;
    p.language = argc == 3 ? argv[2] : "auto";
    // Short live turns are independent. Never seed a silent window with a wake phrase.
    p.single_segment = true;
    std::thread reader(capture);
    while (true) {
        std::unique_lock<std::mutex> guard(lock);
        ready.wait(guard, [] {return done || !pending.empty();});
        if (pending.empty()) break;
        auto frame = std::move(pending.front()); pending.pop_front();
        guard.unlock();
        if (frame.kind == 'h') { std::printf("%u h ok\n", frame.epoch); std::fflush(stdout); continue; }
        auto &v = frame.pcm;
        // Leave ample room for normal speech while bounding runaway decoding
        // on a short burst of noise. Never issue a truncated final as a command.
        // Greedy updates keep the waveform responsive. Reconsider the full
        // utterance with multiple hypotheses before committing an instruction.
        p.strategy = frame.kind == 'P' ? WHISPER_SAMPLING_GREEDY : WHISPER_SAMPLING_BEAM_SEARCH;
        p.max_tokens = 24 + int(v.size() / 1600);
        if (v.size() < 16000) v.resize(16000,0);
        if (whisper_full(ctx,p,v.data(),int(v.size())) != 0) std::exit(6);
        std::string text;
        for (int i=0; i<whisper_full_n_segments(ctx); ++i) {
            if (whisper_full_get_segment_no_speech_prob(ctx, i) >= 0.80f ||
                whisper_full_n_tokens(ctx, i) >= p.max_tokens) {
                text.clear();
                break;
            }
            text += whisper_full_get_segment_text(ctx, i);
        }
        for (char &c : text) if (c == '\n' || c == '\r') c = ' ';
        std::printf("%u %c %s\n",frame.epoch,frame.kind,text.c_str());
        std::fflush(stdout);
    }
    reader.join(); whisper_free(ctx);
}
