// The models the phone app offers, made available on the desktop too.
//
// They mirror `LocalRuntimeCatalog.kt` (same repositories and files). On the
// desktop Hermes downloads them through its Hugging Face route and runs them
// with its own llama.cpp, so the phone build's draft companions (MTP, DSpark)
// are not fetched: decoding here is the standard kind.
import 'package:flutter/foundation.dart';

@immutable
class PhoneLocalModel {
  const PhoneLocalModel({
    required this.id,
    required this.displayName,
    required this.repo,
    required this.filename,
    required this.bytes,
    required this.license,
    required this.ramLabel,
    required this.tools,
    this.catalogId,
  });

  /// Ares's catalogue entry that downloads this model with its drafter and
  /// vision projector. Its row in Small models is that catalogue row.
  final String? catalogId;

  final String id;
  final String displayName;

  /// Hugging Face `owner/name`.
  final String repo;
  final String filename;
  final int bytes;
  final String license;
  final String ramLabel;
  final bool tools;

  /// True when one of Hermes's staged model ids is this file.
  bool matchesStaged(String stagedId) {
    final stem = filename.toLowerCase().replaceAll('.gguf', '');
    return stagedId.toLowerCase().contains(stem);
  }
}

const List<PhoneLocalModel> phoneLocalModels = [
  PhoneLocalModel(
    id: 'qwen3-0.6b-q8_0',
    displayName: 'Qwen3 0.6B (Q8_0)',
    repo: 'Qwen/Qwen3-0.6B-GGUF',
    filename: 'Qwen3-0.6B-Q8_0.gguf',
    bytes: 639446688,
    license: 'Apache-2.0',
    ramLabel: '2 GB+',
    tools: false,
  ),
  PhoneLocalModel(
    id: 'gemma-4-e2b-qat-mtp',
    displayName: 'Gemma 4 E2B (QAT + MTP)',
    repo: 'unsloth/gemma-4-E2B-it-qat-GGUF',
    filename: 'gemma-4-E2B-it-qat-UD-Q4_K_XL.gguf',
    bytes: 2620370976,
    license: 'Apache-2.0',
    ramLabel: '6 GB+',
    tools: true,
    catalogId: 'gemma-4-e2b-qat',
  ),
  PhoneLocalModel(
    id: 'inkling-2-mini-dondon-q2-k-xxs',
    displayName: 'Inkling 2 Mini (Q2_K_XXS)',
    repo: 'kaitchup/Inkling-2-Mini-dondon-GGUF',
    filename: 'Inkling-2-Mini-dondon-Q2_K_XXS.gguf',
    bytes: 6482438688,
    license: 'Apache-2.0',
    ramLabel: '12 GB+',
    tools: true,
  ),
  PhoneLocalModel(
    id: 'minicpm5-15b-a2.5b-q4-k-m',
    displayName: 'MiniCPM5 15B A2.5B (Q4_K_M)',
    repo: 'openbmb/MiniCPM5-15B-A2.5B-GGUF',
    filename: 'MiniCPM5-15B-A2.5B-Q4_K_M.gguf',
    bytes: 9115883936,
    license: 'Apache-2.0',
    ramLabel: '16 GB+',
    tools: true,
  ),
  PhoneLocalModel(
    id: 'qwen4-35b-a3b-tarkh-96e',
    displayName: 'Qwen4 35B A3B 96E (Tarkh)',
    repo: 'RTorney/Qwen4-35B-A3B-Tarkh-Mobile-GGUF',
    filename: 'Qwen4-35B-A3B-Tarkh-Mobile-96E-Turbo-Q4Core-Q2-PV.gguf',
    bytes: 10842199232,
    license: 'Apache-2.0',
    ramLabel: '12 GB+',
    tools: true,
  ),
];
