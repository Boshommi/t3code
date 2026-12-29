import type { SpeechModel } from "./model.ts";

// TinyASR is GPL-3.0. T3 Code never ships it: these pinned files come from upstream when someone
// downloads a TinyASR model, and run only in the isolated speech worker.
const ENGINE_REVISION = "8bdecc4d2bdd3eb53f3c7961372f8b102ea86dd0";
const MODELS_REVISION = "fd84d0d9d53869464859e521b7e783ddae89f056";
const PACK_SUFFIX = ".tzf.gz";

const modelUrl = (filename: string) =>
  `https://huggingface.co/TelegramMessenger/TinyASR/resolve/${MODELS_REVISION}/models/${filename}`;

/** Every pack needs all of these: the engine, its voice detector, and its language detector. */
const RUNTIME_FILES = [
  {
    id: "tinyasr/engine",
    revision: ENGINE_REVISION,
    filename: "tinyasr-relaxed.wasm",
    url: `https://raw.githubusercontent.com/dkaraush/tinyasr/${ENGINE_REVISION}/web/tinyasr-relaxed.wasm`,
    size: 881_201,
    sha256: "02f5b68c069a71596817992adfdfeb1657e979b39fdb9463c48ecbef7acf1e1d",
  },
  {
    id: "tinyasr/silero_vad",
    revision: MODELS_REVISION,
    filename: "silero_vad.onnx.gz",
    url: modelUrl("silero_vad.onnx.gz"),
    size: 1_936_861,
    sha256: "4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13",
  },
  {
    id: "tinyasr/tinylid",
    revision: MODELS_REVISION,
    filename: "tinylid.bin.gz",
    url: modelUrl("tinylid.bin.gz"),
    size: 3_877_996,
    sha256: "40237963d6012b31ac8a62a3efe887f0a1a1a07ed6dd99bf0b3e48b739029876",
  },
] as const;

// Pack, display name, languages, size, SHA-256. Languages follow upstream's own demo, which offers
// English only from en-ru-uk.
const PACKS: ReadonlyArray<readonly [string, string, string, number, string]> = [
  [
    "en-ru-uk",
    "English, Russian, Ukrainian",
    "en ru uk",
    33_400_935,
    "5215d4e6c90b9c119f1267862d83833ba5b6ea9c28c5df4ebefe4265e26f2f53",
  ],
  [
    "en-es-it-pt",
    "Spanish, Italian, Portuguese",
    "es it pt",
    32_201_841,
    "7f2dcfcf16abd076769291aff538afa48ae08697c1ec69b90c7b9896f28b2e20",
  ],
  [
    "fr-de",
    "French, German",
    "fr de",
    32_274_593,
    "bad824503ae2250abab9004e36e863746e540209e01200a2294314e185a6b226",
  ],
  [
    "pl-cs-sk",
    "Polish, Czech, Slovak",
    "pl cs sk",
    31_813_763,
    "66ecf9a7b787e9dc77e8b1eb56357e38f309101ea8c531825b34961f8da891fd",
  ],
  [
    "nl-sv-no-da-is-af",
    "Dutch, Nordic, Afrikaans",
    "nl sv no da is af",
    38_278_216,
    "f3953e13b986071c11fc333ae6d9ca973fc0a67e9364fb5203e4ac7082e8d234",
  ],
  [
    "bg-sr-hr-bs-sl-mk",
    "South Slavic",
    "bg sr hr bs sl mk",
    36_792_910,
    "5a0818f88129b4ca15a6e5684901329a056661d9b8b8025d69ac8bb242d9d189",
  ],
  [
    "ro-sq",
    "Romanian, Albanian",
    "ro sq",
    36_809_390,
    "3ded1e7a2330cf38ebabbf1521d90f91ab6f3c32fbf01be009910fc190546d91",
  ],
  [
    "hu-fi-et",
    "Hungarian, Finnish, Estonian",
    "hu fi et",
    37_774_766,
    "1a9748a89206e1dd0d34111d36e9c26e6ce81118da9258287601adcaaebca353",
  ],
  [
    "lt-lv",
    "Lithuanian, Latvian",
    "lt lv",
    36_807_639,
    "908d833e27a77289c20ff114b9567e45836d33eb7b79af037df649906b7d6991",
  ],
  [
    "el",
    "Greek",
    "el",
    35_845_004,
    "d3f8672c1908d2bcc34c92ee33b32ea89deea0c0e94559b923d5b4a7f3cc2361",
  ],
  [
    "be",
    "Belarusian",
    "be",
    36_771_925,
    "550c75a2e67f7d9a8f9a294a30d174ea3d4e6823035ce7905581f034c406f744",
  ],
  [
    "tr-az",
    "Turkish, Azerbaijani",
    "tr az",
    31_313_496,
    "8c24de3262e4615cb0734a32be7ebf9e48eaddf60d9a9bfd4f95d16bb0691a78",
  ],
  [
    "kk-ky",
    "Kazakh, Kyrgyz",
    "kk ky",
    37_766_858,
    "9af0bc3bb49824d7c5e02a9f81118b19d5d8984af75479a8ab18e8e0ccc7bd12",
  ],
  [
    "uz",
    "Uzbek",
    "uz",
    34_192_838,
    "28593eb4d94907077162a508c3953913e25ee1ae7e1c49888812e86e4a955546",
  ],
  [
    "tt-ba",
    "Tatar, Bashkir",
    "tt ba",
    37_754_681,
    "3417ec872ce7cd9fff0935534a01d788d05b66d5c3e1b6c84f2b46d020442052",
  ],
  [
    "tg",
    "Tajik",
    "tg",
    36_742_394,
    "362f72d70df36b7c7dfeb78b440165d2c3035468dcb39eed0997aa371ebe2f69",
  ],
  [
    "tk",
    "Turkmen",
    "tk",
    36_778_359,
    "17c8a03f92f6a80f3d20536fea81b685b8fe801f7b2226c767cf0f27fb27c967",
  ],
  [
    "mn",
    "Mongolian",
    "mn",
    36_715_471,
    "4ad0c074a4996f2e7de27a96504b5967fb53dc218b1c701c7c7b34d87f50f295",
  ],
  [
    "ka-hy",
    "Georgian, Armenian",
    "ka hy",
    36_813_389,
    "28977ea8f4dae34968e1bc8f717dc8c34773fdbad97e5991c4fa369e22e5d73b",
  ],
  [
    "ar",
    "Arabic",
    "ar",
    31_288_180,
    "ab77dcb6a17fd2b4b0d0ecf1534f6b1147ab28dbabcd6e5a4c4340bdd5eeb4e3",
  ],
  [
    "fa",
    "Persian",
    "fa",
    35_815_690,
    "88dce8f9af55e337f325834222808017fe5764a35e5a8ac52375b4779808e71f",
  ],
  [
    "he",
    "Hebrew",
    "he",
    37_799_563,
    "dcda824d137c690816796803af6dfccaab82beb3a1d9387e446803b12aa2d365",
  ],
  [
    "ku",
    "Kurdish",
    "ku",
    36_787_158,
    "142e1985f19571e75761fecd7d40d27d67f6c21090e4245cdebbb28205b08ae8",
  ],
  [
    "am",
    "Amharic",
    "am",
    36_730_123,
    "51a75b6df8bdc1b1d220015c5a9849499dfe63b8e1c59b7e9d4fa5777f6bb827",
  ],
  [
    "hi-mr-ur",
    "Hindi, Marathi, Urdu",
    "hi mr ur",
    31_845_582,
    "e3e961db0dfb0fc7508b70015280a1e7aae97d5a458840ca08b7d475e59a94ed",
  ],
  [
    "bn",
    "Bengali",
    "bn",
    35_834_382,
    "acf676cdf33b97072f83224a5af7af105f1a4d86d7e448b6a4afc5d387cba791",
  ],
  [
    "gu-bn-pa-si-or-as",
    "Gujarati, Punjabi, Bengali and more",
    "gu bn pa si or as",
    38_290_793,
    "5199fb8981ed019731d7baa1b078043607814b9c10ee76f0ef741a4583d9c83d",
  ],
  [
    "ta-te-kn-ml",
    "Tamil, Telugu, Kannada, Malayalam",
    "ta te kn ml",
    38_749_394,
    "650a602c38c3472f0edc7aed79419fa059dc1b8887dc2e49e2333503add04853",
  ],
  [
    "zh",
    "Chinese",
    "zh",
    37_248_428,
    "533cd1ccf30fc6f4e0308dfa81f80f0323bacc51a927c1850a24e7a8e176bb59",
  ],
  [
    "yue",
    "Cantonese",
    "yue",
    39_728_127,
    "8e7cce5aed5c546930259bb7f0eb5073b72194c2a403775b5b30e00c32fec29e",
  ],
  [
    "ja",
    "Japanese",
    "ja",
    38_764_152,
    "a45ae9ceefd835f445129186d305162ee40a2c7603b2c8bd762e4a51cbb303d7",
  ],
  [
    "ko",
    "Korean",
    "ko",
    37_771_646,
    "90628502ceb88b0d06f7d47a0d01f2a2c5be7ff5df940050c8a58837396a24f0",
  ],
  [
    "vi",
    "Vietnamese",
    "vi",
    36_794_068,
    "57435cb0ccc03aabd571b15fe550dcb5474f7abc75d4e7f541aaa7d5cf6d25fe",
  ],
  [
    "th-lo",
    "Thai, Lao",
    "th lo",
    36_804_870,
    "0293cfe94a3a344c308365e348570427d6436f7bcc737da961d69eedc4c2b7d8",
  ],
  [
    "my",
    "Burmese",
    "my",
    35_838_550,
    "d0deec7b8c745e5f66424c3b98e745d300b0c5f881372a040216dfcbdffda7ce",
  ],
  [
    "en-km",
    "Khmer",
    "km",
    30_127_841,
    "3c967ecf85208ef859f8610084df306b844f01a82f072aeda1413f960774d590",
  ],
  [
    "id-ms",
    "Indonesian, Malay",
    "id ms",
    31_307_736,
    "5f4dc3a9a59b4ffbac3dfcef3cbd487c1859cb3967f38c1400e7a85230ae7eac",
  ],
];

export const TINY_ASR_MODELS: readonly SpeechModel[] = PACKS.map(
  ([pack, name, languages, size, sha256]) => ({
    id: `tinyasr/${pack}`,
    revision: MODELS_REVISION,
    name: `TinyASR ${name}`,
    description: "Tiny download that runs on any CPU. Less accurate than larger models",
    filename: `${pack}${PACK_SUFFIX}`,
    url: modelUrl(`${pack}${PACK_SUFFIX}`),
    size,
    sha256,
    languages: languages.split(" "),
    accuracy: 0,
    speed: 0,
    // Upstream's scores use another reference setup, so they cannot rank beside the catalog's.
    benchmark: { accuracy: {}, secondsPer30s: { cpu: null, accelerated: null } },
    recommended: false,
    supportsStreaming: false,
    supportsLanguageDetection: true,
    supportsTranslation: false,
    runtimeFiles: RUNTIME_FILES,
  }),
);

/** The model store keeps every file in one folder, so a pack's engine files are its siblings. */
export function tinyAsrFiles(modelPath: string) {
  if (!modelPath.endsWith(PACK_SUFFIX)) return undefined;
  const directory = modelPath.slice(
    0,
    Math.max(...["/", "\\"].map((s) => modelPath.lastIndexOf(s))) + 1,
  );
  const [engine, vad, languageDetector] = RUNTIME_FILES;
  return {
    pack: modelPath,
    engine: directory + engine.filename,
    vad: directory + vad.filename,
    languageDetector: directory + languageDetector.filename,
  };
}
