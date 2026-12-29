/** Runs TinyASR's WebAssembly build behind the subset of transcribe-cpp's model API used here. */
// oxlint-disable-next-line no-unused-vars -- The dictation script calls this in the same process.
const loadTinyAsrModel = async (files) => {
  const { readFile } = await import("node:fs/promises");
  const { gunzipSync } = await import("node:zlib");
  const [engine, pack, vad, languageDetector] = await Promise.all([
    readFile(files.engine),
    ...[files.pack, files.vad, files.languageDetector].map(async (file) =>
      gunzipSync(await readFile(file)),
    ),
  ]);
  const { instance } = await WebAssembly.instantiate(engine, {
    env: { now: () => performance.now() / 1000 },
  });
  const wasm = instance.exports;
  // Memory can grow in any call, which detaches earlier views, so take a new one each time.
  const memory = () => new Uint8Array(wasm.memory.buffer);
  const readText = (pointer) => {
    const bytes = memory();
    return Buffer.from(bytes.subarray(pointer, bytes.indexOf(0, pointer))).toString("utf8");
  };
  const withBytes = (bytes, use) => {
    const pointer = wasm.tinyasr_alloc(bytes.byteLength);
    try {
      memory().set(bytes, pointer);
      return use(pointer, bytes.byteLength);
    } finally {
      wasm.tinyasr_dealloc(pointer, bytes.byteLength);
    }
  };
  const withText = (text, use) => withBytes(Buffer.from(`${text}\0`), use);
  // Calls that can fail return 0 and write the reason into a buffer they are given.
  const orThrow = (create) =>
    withBytes(new Uint8Array(512), (error, size) => {
      const pointer = create(error, size);
      if (!pointer) throw new Error(`TinyASR: ${readText(error) || "unknown failure"}`);
      return pointer;
    });

  const { model, detector } = withBytes(vad, (vadPointer, vadSize) => {
    const loaded = withBytes(pack, (pointer, size) =>
      orThrow((error, errorSize) =>
        wasm.tinyasr_load(pointer, size, vadPointer, vadSize, error, errorSize),
      ),
    );
    const identifier = withBytes(languageDetector, (pointer, size) =>
      wasm.tinylid_load(pointer, size),
    );
    if (!identifier || wasm.tinylid_set_vad(identifier, vadPointer, vadSize) !== 0)
      throw new Error("TinyASR: could not load the language detector");
    return { model: loaded, detector: identifier };
  });
  const languages = Array.from({ length: wasm.tinyasr_lang_count(model) }, (_, index) =>
    readText(wasm.tinyasr_lang(model, index)),
  );

  /** The spoken language among the pack's own, or undefined when no speech is heard. */
  const detect = (audio, samples) =>
    withText(languages.join(","), (candidates) =>
      withBytes(new Uint8Array(32), (output, size) =>
        wasm.tinylid_detect(detector, audio, samples, candidates, output, size, 0) === 1
          ? readText(output)
          : undefined,
      ),
    );

  const recognize = (audio, samples, language) => {
    const file = withText(language, (code) =>
      orThrow((error, size) => wasm.tinyasr_file_new(model, code, 0, error, size)),
    );
    try {
      wasm.tinyasr_file_push(file, audio, samples);
      wasm.tinyasr_file_finish(file);
      let text = "";
      for (let piece; (piece = wasm.tinyasr_file_next(file));)
        for (const word of JSON.parse(readText(piece)))
          text += word.join || !text ? word.text : ` ${word.text}`;
      return text;
    } finally {
      wasm.tinyasr_file_free(file);
    }
  };

  return {
    backend: "cpu",
    capabilities: { supportsStreaming: false, supportsTranslate: false, maxAudioMs: 0, languages },
    supports: () => false,
    createSession: () => {
      // TinyASR needs exactly one language. Keep the one first heard for the whole recording, so
      // a short later chunk cannot flip it.
      let heard;
      return {
        run: async (pcm, options) =>
          withBytes(new Uint8Array(pcm.buffer, pcm.byteOffset, pcm.byteLength), (audio) => {
            if (!options.language) heard ??= detect(audio, pcm.length);
            return {
              text: recognize(audio, pcm.length, options.language ?? heard ?? languages[0]),
            };
          }),
        dispose() {},
      };
    },
  };
};
