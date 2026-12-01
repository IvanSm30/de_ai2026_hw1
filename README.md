# ДЗ-1. ClinicalTrials.gov → PostgreSQL

[Ноутбук](notebooks/etl.ipynb) выгружает завершённые исследования по астме и записывает их в PostgreSQL.

## Источник

ClinicalTrials.gov — реестр клинических исследований. REST API v2 отдаёт JSON без ключа. Запрос отправляется на `GET https://clinicaltrials.gov/api/v2/studies`. [Документация API](https://clinicaltrials.gov/data-api/api)

На 1 декабря 2026 года в реестре было 613 955 исследований. По запросу `query.cond=asthma` со статусом `filter.overallStatus=COMPLETED` API вернул 3 578 записей.

Выбрал этот API, чтобы поработать с пагинацией и собрать таблицу из вложенных записей с разными форматами даты и возраста.

### Пример записи

Сокращённая запись из массива `studies` в ответе API.

```json
{
  "protocolSection": {
    "identificationModule": {
      "nctId": "NCT01227083",
      "briefTitle": "2nd_Computerized Asthma Specific Quality of Life(cAQOL)"
    },
    "statusModule": {
      "overallStatus": "COMPLETED",
      "startDateStruct": {"date": "2010-10"},
      "completionDateStruct": {"date": "2012-07", "type": "ACTUAL"}
    },
    "conditionsModule": {"conditions": ["Persistent Asthma Patient"]},
    "designModule": {
      "studyType": "OBSERVATIONAL",
      "enrollmentInfo": {"count": 150, "type": "ACTUAL"}
    }
  },
  "hasResults": false
}
```

## Схема данных

В таблице `clinical.studies` одна строка на исследование. Все модули в путях JSON находятся внутри `protocolSection`.

| Поле JSON | Тип JSON | Колонка PostgreSQL | Тип SQL |
| --- | --- | --- | --- |
| `identificationModule.nctId` | string | `nct_id` | TEXT, PK |
| `identificationModule.briefTitle` | string | `brief_title` | TEXT |
| `identificationModule.officialTitle` | string | `official_title` | TEXT |
| `identificationModule.organization.fullName` | string | `organization` | TEXT |
| `statusModule.overallStatus` | string | `overall_status` | TEXT |
| `statusModule.startDateStruct.date` | string | `start_date` | DATE |
| `statusModule.completionDateStruct.date` | string | `completion_date` | DATE |
| `designModule.studyType` | string | `study_type` | TEXT |
| `designModule.phases` | string[] | `phases` | TEXT[] |
| `designModule.designInfo.allocation` | string | `allocation` | TEXT |
| `designModule.enrollmentInfo.count` | integer | `enrollment_count` | INTEGER |
| `designModule.enrollmentInfo.type` | string | `enrollment_type` | TEXT |
| `sponsorCollaboratorsModule.leadSponsor.name` | string | `lead_sponsor` | TEXT |
| `sponsorCollaboratorsModule.leadSponsor.class` | string | `sponsor_class` | TEXT |
| `conditionsModule.conditions` | string[] | `conditions` | TEXT[] |
| `armsInterventionsModule.interventions[].name` | string в каждом объекте | `interventions` | TEXT[] |
| `eligibilityModule.sex` | string | `eligibility_sex` | TEXT |
| `eligibilityModule.minimumAge` | string | `minimum_age_years` | NUMERIC(5,2) |
| `eligibilityModule.maximumAge` | string | `maximum_age_years` | NUMERIC(5,2) |
| `hasResults` | boolean | `has_results` | BOOLEAN |
| — | — | `loaded_at` | TIMESTAMPTZ NOT NULL DEFAULT now() |

Неполную дату дополняем до первого дня месяца или года (`2010-10` → `2010-10-01`). Возраст переводим в годы и округляем до сотых.

## Как идёт загрузка

```mermaid
flowchart LR
    API["ClinicalTrials.gov"] --> E["Extract: страницы API"]
    E --> T["Transform: таблица pandas"]
    T --> L["Load: INSERT"]
    L --> DB[("PostgreSQL 16 / clinical.studies")]
```

Запрашиваем до 1 000 записей за страницу и переходим дальше по `nextPageToken`. При временной ошибке HTTP повторяем запрос с задержкой. Перед загрузкой сверяем число полученных записей с `totalCount`. При повторном запуске `ON CONFLICT (nct_id) DO NOTHING` пропускает строки, которые уже есть в базе.

## Запуск

Понадобятся Docker Compose и `uv`.

```bash
git clone https://github.com/IvanSm30/de_ai2026_hw1.git
cd de_ai2026_hw1
cp .env.example .env
```

Если порт `5432` занят, поменяйте `POSTGRES_PORT` в `.env`, например на `5433`. Compose и ноутбук читают этот файл.

```bash
docker compose up -d --wait
uv sync --locked
```

Откройте `notebooks/etl.ipynb` с ядром Python из `.venv` и нажмите **Run All**. Для запуска через браузер используйте Jupyter Notebook.

```bash
uv run --locked --with notebook jupyter notebook notebooks/etl.ipynb
```

Последняя ячейка выполняет `SELECT COUNT(*) FROM clinical.studies` и показывает первые пять строк по `nct_id`. Файл `requirements.txt` выгружен из `uv.lock` для сдачи.

## Результат

1 декабря 2026 года ноутбук запустили дважды. Перед первым прогоном таблица была пустой.

| Запуск | Добавлено | Всего строк |
| --- | ---: | ---: |
| Первый | 3 578 | 3 578 |
| Повторный | 0 | 3 578 |

![Последняя ячейка после первого прогона](docs/etl-result.png)

## Что можно улучшить

- Обновлять поля через `ON CONFLICT DO UPDATE`, чтобы учитывать правки записей в реестре.
- Сохранять JSON-страницы, чтобы проверять преобразования без повторных запросов к API.
