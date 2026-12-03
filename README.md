# localAIs

Чек-листы для локального запуска LLM через **llama.cpp** (Windows, NVIDIA GPU).

## Документы

| Модель | Железо | Файл |
| --- | --- | --- |
| Qwen3.6-35B-A3B (MoE) | i7-14700KF, 32 GB, RTX 3060 **12 GB** | [qwen3.6-llama-cpp-checklist.md](qwen3.6-llama-cpp-checklist.md) |
| BioMistral-7B-Instruct Q4_K_M | i5-11500, 32 GB, RTX 3060 Ti **8 GB** | [biomistral-7b-instruct-q4km-checklist.md](biomistral-7b-instruct-q4km-checklist.md) |
| MedGemma 1.5 4B Q8_0 | i5-11500, 32 GB, RTX 3060 Ti **8 GB** | [scripts/install-medgemma.ps1](scripts/install-medgemma.ps1) |

BioMistral — **только для исследований**, не для клинической практики (см. disclaimer в чек-листе).

MedGemma ставится скриптом и читает бланки и снимки только как черновик перед врачом. Диагноз по её ответу не ставят.

Файл `.ps1` нельзя запускать двойным щелчком: Windows пишет, что выполнение сценариев отключено. Вставьте в PowerShell одну строку, политику менять не нужно:

```powershell
Invoke-WebRequest -Uri "https://raw.githubusercontent.com/telebekht/localAIs/master/scripts/install-medgemma.ps1" -OutFile "$env:USERPROFILE\install-medgemma.ps1"; & ([scriptblock]::Create((Get-Content -LiteralPath "$env:USERPROFILE\install-medgemma.ps1" -Raw)))
```
