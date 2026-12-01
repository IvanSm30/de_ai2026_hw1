# ДЗ-1. ETL-пайплайн: ClinicalTrials.gov API → PostgreSQL

Jupyter-ноутбук `notebooks/etl.ipynb` разово извлекает данные о клинических исследованиях из публичного REST API ClinicalTrials.gov v2, приводит их к плоской схеме и загружает в PostgreSQL, поднятый в Docker. Повторный запуск не создаёт дубликатов.

---

## 1. Источник данных

| | |
| :--- | :--- |
| **Название** | ClinicalTrials.gov API v2 — официальный реестр клинических исследований (NLM/NIH, США) |
| **Тип** | публичный REST API, формат ответа JSON, ключ не требуется |
| **Endpoint** | `GET https://clinicaltrials.gov/api/v2/studies` |
| **Документация** | https://clinicaltrials.gov/data-api/api |
| **Объём реестра** | 613 955 исследований всего (проверено 2026-12-01 через `countTotal=true`) |
| **Скоуп пайплайна** | `query.cond=asthma&filter.overallStatus=COMPLETED` — **3 578 записей** на дату проверки (≈ 4 страницы по 1000 записей) |

**Почему выбран этот источник.** Клинические исследования — живые медицинские данные с богатой вложенной структурой (модули протокола: статусы, спонсоры, дизайн, условия, вмешательства), что даёт содержательный Transform. API современный, без ключа, с честной курсорной пагинацией; в отличие от openFDA доступен из сети без VPN.

### 1.1 Параметры запроса

| Параметр | Тип | Описание |
| :--- | :--- | :--- |
| `query.cond` | string | поиск по заболеванию/состоянию, например `asthma` |
| `filter.overallStatus` | enum | статус исследования: `COMPLETED`, `RECRUITING`, `TERMINATED`, … |
| `pageSize` | int 1..1000 | размер страницы (макс. 1000 проверен живым запросом) |
| `pageToken` | string | курсор следующей страницы из `nextPageToken` предыдущего ответа |
| `countTotal` | bool | добавить в ответ `totalCount` — общий объём по запросу |
| `fields` | string[] | вернуть только нужные модули JSON (сокращает трафик) |

**Пагинация — курсорная:** первый запрос без `pageToken`, дальше каждый ответ содержит `nextPageToken`; его передаём в следующий запрос, пока токен приходит. На последней странице токена нет. `countTotal=true` позволяет сверить суммарное число извлечённых записей с `totalCount`.

### 1.2 Коды ответов и ошибки

| Ответ | Ситуация | Тело |
| :--- | :--- | :--- |
| `200` | успех, включая пустой результат | JSON: `{"totalCount": 0, "studies": []}` |
| `400` | неизвестный/невалидный параметр | **просто текст, не JSON** (например, `` `bogusParam` is unknown parameter ``) — при обработке ошибок нельзя полагаться на JSON-парсинг |
| `429` | слишком частые запросы | нужен backoff при повторах |

### 1.3 Схема данных источника

Ответ содержит `totalCount`, `studies[]` и опциональный `nextPageToken`. Каждое исследование — вложенный объект `protocolSection` из модулей. Поля, используемые пайплайном:

| Путь в JSON | Тип | Описание | Пример |
| :--- | :--- | :--- | :--- |
| `protocolSection.identificationModule.nctId` | string | уникальный ID исследования | `NCT02546635` |
| `…identificationModule.briefTitle` | string | краткое название | `Potential Food Effect And Repeated Dosing…` |
| `…identificationModule.officialTitle` | string | полное название | — |
| `…identificationModule.organization.fullName` | string | организация-регистратор | `Artax Biopharma Inc` |
| `…statusModule.overallStatus` | enum string | статус | `COMPLETED` |
| `…statusModule.startDateStruct.date` | string | дата старта, точность варьирует: `YYYY` / `YYYY-MM` / `YYYY-MM-DD` | `2015-08` |
| `…statusModule.completionDateStruct.date` | string | дата завершения (та же вариативность) | `2016-01` |
| `…sponsorCollaboratorsModule.leadSponsor.name` | string | спонсор | `Artax Biopharma Inc` |
| `…sponsorCollaboratorsModule.leadSponsor.class` | enum string | класс спонсора | `INDUSTRY` / `NIH` / `OTHER` |
| `…conditionsModule.conditions[]` | string[] | заболевания/состояния | `["Healthy"]` |
| `…designModule.studyType` | enum string | тип исследования | `INTERVENTIONAL` / `OBSERVATIONAL` |
| `…designModule.phases[]` | string[] | фазы (для interventionaльных) | `["PHASE1"]` |
| `…designModule.designInfo.allocation` | enum string | способ распределения | `RANDOMIZED` |
| `…designModule.enrollmentInfo.count` | int | число участников | `32` |
| `…designModule.enrollmentInfo.type` | enum string | фактическое или ожидаемое | `ACTUAL` / `ESTIMATED` |
| `…armsInterventionsModule.interventions[]` | object[] | вмешательства: `type`, `name` | `{DRUG, AX-024.HCl}` |
| `…eligibilityModule.sex` | enum string | пол участников | `ALL` / `MALE` / `FEMALE` |
| `…eligibilityModule.minimumAge` | string | возраст, «число + единица» | `18 Years` |
| `…eligibilityModule.maximumAge` | string | возраст, «число + единица» | `55 Years` |
| `hasResults` | bool | опубликованы ли результаты | `false` |

Нюансы, которые учитывает Transform: неполные даты (`2015-08`) требуют нормализации; возраст — строка с единицей измерения (`Years` / `Months` / `Weeks`), приводится к годам; `conditions` и `interventions` — списки.

### 1.4 Пример ответа (сокращённый, реальный ответ API от 2026-12-01)

```json
{
 "protocolSection": {
  "identificationModule": {
   "nctId": "NCT02546635",
   "orgStudyIdInfo": { "id": "AX-024.HCl-1.02" },
   "organization": { "fullName": "Artax Biopharma Inc", "class": "INDUSTRY" },
   "briefTitle": "Potential Food Effect And Repeated Dosing of AX-024.HCl In Healthy Subjects",
   "officialTitle": "A Safety, Tolerability, and Pharmacokinetic Clinical Trial of AX-024.HCl ..."
  },
  "statusModule": {
   "overallStatus": "COMPLETED",
   "startDateStruct": { "date": "2015-08" },
   "primaryCompletionDateStruct": { "date": "2015-12", "type": "ACTUAL" },
   "completionDateStruct": { "date": "2016-01" }
  },
  "sponsorCollaboratorsModule": {
   "leadSponsor": { "name": "Artax Biopharma Inc", "class": "INDUSTRY" }
  },
  "conditionsModule": { "conditions": ["Healthy"] },
  "designModule": {
   "studyType": "INTERVENTIONAL",
   "phases": ["PHASE1"],
   "designInfo": { "allocation": "RANDOMIZED", "interventionModel": "CROSSOVER" },
   "enrollmentInfo": { "count": 32, "type": "ACTUAL" }
  },
  "armsInterventionsModule": {
   "interventions": [{ "type": "DRUG", "name": "AX-024.HCl" }]
  },
  "eligibilityModule": {
   "sex": "MALE",
   "healthyVolunteers": true,
   "minimumAge": "18 Years",
   "maximumAge": "55 Years"
  }
 },
 "hasResults": false
}
```

---

## 2. Целевая таблица

PostgreSQL 16 (Docker). Таблица `clinical_trials`, одна строка — одно исследование:

| Колонка | Тип | Источник (путь в JSON) |
| :--- | :--- | :--- |
| `nct_id` | TEXT, PK | `identificationModule.nctId` |
| `brief_title` | TEXT | `identificationModule.briefTitle` |
| `official_title` | TEXT | `identificationModule.officialTitle` |
| `organization` | TEXT | `identificationModule.organization.fullName` |
| `overall_status` | TEXT | `statusModule.overallStatus` |
| `start_date` | DATE | `statusModule.startDateStruct.date` (неполная дата → 1-е число месяца) |
| `completion_date` | DATE | `statusModule.completionDateStruct.date` (та же нормализация) |
| `study_type` | TEXT | `designModule.studyType` |
| `phases` | TEXT[] | `designModule.phases` |
| `allocation` | TEXT, NULL | `designModule.designInfo.allocation` |
| `enrollment_count` | INTEGER | `designModule.enrollmentInfo.count` |
| `enrollment_type` | TEXT | `designModule.enrollmentInfo.type` |
| `lead_sponsor` | TEXT | `leadSponsor.name` |
| `sponsor_class` | TEXT | `leadSponsor.class` |
| `conditions` | TEXT[] | `conditionsModule.conditions` |
| `interventions` | TEXT[] | `interventions[].name` |
| `eligibility_sex` | TEXT | `eligibilityModule.sex` |
| `minimum_age_years` | NUMERIC | `minimumAge`, нормализовано к годам |
| `maximum_age_years` | NUMERIC | `maximumAge`, нормализовано к годам |
| `has_results` | BOOLEAN | `hasResults` |
| `loaded_at` | TIMESTAMPTZ | метка времени загрузки |

**Идемпотентность:** PK по `nct_id` + `INSERT … ON CONFLICT (nct_id) DO NOTHING` — повторный запуск не создаёт дубли.

---

## 3. Архитектура пайплайна

```mermaid
flowchart LR
    A["ClinicalTrials.gov API v2<br/>GET /api/v2/studies"] -- "requests:<br/>курсорная пагинация pageToken" --> B["Extract<br/>страницы по 1000 записей"]
    B -- "list[dict] JSON" --> C["Transform (pandas)<br/>типы, нормализация дат и возрастов,<br/>разворот списков, дедуп"]
    C -- "psycopg2:<br/>ON CONFLICT (nct_id) DO NOTHING" --> D[("PostgreSQL 16<br/>docker compose")]
```

---

## 4. Как запустить

> Раздел будет дополнен после реализации — шаги уже зафиксированы.

1. `git clone <repo>` и перейти в каталог проекта.
2. `cp .env.example .env` — при необходимости поправить пароль/порты.
3. `docker compose up -d` — поднимает PostgreSQL 16 с healthcheck и `init/init.sql`.
4. Установить зависимости: `uv sync` (или `pip install -r requirements.txt`).
5. Открыть `notebooks/etl.ipynb` и запустить сверху вниз (Run All).
6. Проверка: последняя ячейка выполняет `SELECT COUNT(*)` и выводит первые 5 строк таблицы; повторный запуск ноутбука не меняет `COUNT(*)`.

## 5. Результат

> Скриншот/вывод последней ячейки будет добавлен после первого прогона.

## 6. Что можно улучшить

- Инкрементальная загрузка по датам регистрации (`filter.studyFirstPostDate`) вместо полного скоупа.
- `ON CONFLICT (nct_id) DO UPDATE` — отслеживать обновления статусов уже загруженных исследований.
- Сырой слой: сохранять исходные JSON-страницы в S3/MinIO перед трансформацией.
- Кеширование сырых ответов на диск — воспроизводимость без повторных обращений к API.
- ClickHouse как аналитическая цель и оркестрация (Airflow) по расписанию.
