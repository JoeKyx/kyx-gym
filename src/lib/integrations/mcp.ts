import { z } from 'zod';

import { inputs, Operation, toolScopes } from '@/lib/integrations/contracts';

// Convert the deliberately small schema vocabulary used by our tools. Runtime parsing
// always uses the original Zod schema; unsupported additions fail during tools/list.
export function jsonSchema(schema: z.ZodTypeAny): Record<string, unknown> {
  if (schema instanceof z.ZodEffects) {
    if (schema._def.effect.type !== 'refinement')
      throw new Error('Unsupported tool schema effect');
    return jsonSchema(schema.innerType());
  }
  if (schema instanceof z.ZodOptional || schema instanceof z.ZodDefault)
    return jsonSchema(schema._def.innerType);
  if (schema instanceof z.ZodNullable)
    return { anyOf: [jsonSchema(schema._def.innerType), { type: 'null' }] };
  if (schema instanceof z.ZodObject) {
    const shape = schema.shape as Record<string, z.ZodTypeAny>;
    return {
      type: 'object',
      properties: Object.fromEntries(
        Object.entries(shape).map(([k, v]) => [k, jsonSchema(v)])
      ),
      required: Object.entries(shape)
        .filter(([, v]) => !v.isOptional())
        .map(([k]) => k),
      additionalProperties: false,
    };
  }
  if (schema instanceof z.ZodArray)
    return {
      type: 'array',
      items: jsonSchema(schema.element),
      ...(schema._def.minLength
        ? { minItems: schema._def.minLength.value }
        : {}),
      ...(schema._def.maxLength
        ? { maxItems: schema._def.maxLength.value }
        : {}),
    };
  if (schema instanceof z.ZodEnum)
    return { type: 'string', enum: schema.options };
  if (schema instanceof z.ZodString)
    return {
      type: 'string',
      ...(schema.isDatetime ? { format: 'date-time' } : {}),
      ...(schema.minLength !== null ? { minLength: schema.minLength } : {}),
      ...(schema.maxLength !== null ? { maxLength: schema.maxLength } : {}),
    };
  if (schema instanceof z.ZodNumber)
    return {
      type: schema.isInt ? 'integer' : 'number',
      ...(schema.minValue !== null ? { minimum: schema.minValue } : {}),
      ...(schema.maxValue !== null ? { maximum: schema.maxValue } : {}),
    };
  throw new Error('Unsupported tool schema');
}
const descriptions: Partial<Record<Operation, string>> = {
  list_cardio_sessions:
    'Eigene Ausdauer- und Intervall-Einheiten, neueste zuerst. after = ID der letzten Einheit.',
  get_cardio_session:
    'Eigene Ausdauer-Einheit mit wiederholten Phasen, Dauer, Tempo und Distanz lesen.',
  create_cardio_session:
    'Ausdauer-Einheit planen oder als abgeschlossen erfassen. rounds wiederholt die Phasen in Reihenfolge, z. B. zehnmal Laufen und Gehen. Tempo in km/h, Dauer in Sekunden, Distanz in km. request_id bei Wiederholung beibehalten.',
  get_workout_sets:
    'Eigene Sätze eines Workout-Items mit getrennten Ziel- und Istwerten. after = letzte Satz-ID; maximal 50 je Seite.',
  get_exercise:
    'Öffentliche oder eigene Übung anhand der exakten Versions-ID lesen, inklusive Kategorien und Muskel-IDs.',
  exercise_metadata:
    'Gültige Kategorien oder Muskeln für die Übungsanlage; after = letzte ID.',
  list_workouts:
    'Eigene aktive und abgeschlossene Workouts, neueste zuerst: created_at (Trainingsbeginn) absteigend, bei gleicher Zeit ID absteigend; fehlende Zeit zuletzt. Optional from inklusive und to exklusiv filtern created_at, nicht finished_at. ISO-8601-Zeitstempel mit Z oder UTC-Offset und maximal 6 Nachkommastellen erforderlich; from muss vor to liegen. Standard limit=20, maximal 50. Folgeseite: after = ID des letzten Ergebnisses, gleiche Filter beibehalten; leeres Array beendet die Liste. Unbekannte/gelöschte Cursor sind ungültig: ohne after neu beginnen. Nur bestätigte Sätze zählen als Leistung.',
  get_workout:
    'Eigenes Workout mit ursprünglichem Plan und Feedback. Items nach ID paginiert: after = letzte Item-ID. Je Item erste 50 Sätze, weitere über get_workout_sets. actual=null bedeutet nicht bestätigt.',
  exercise_history:
    'Bestätigte Ausführungen der gewählten Übung über alle eigenen, zugänglichen Versionen hinweg, neueste zuerst nach Workout-Beginn und Workout-Item-ID. Über search_exercises den Namen suchen und die aktuelle exercise_id verwenden; jede Ausführung enthält ihre tatsächliche exercise_id und alle bestätigten Satzwerte einschließlich Anstrengung. Ohne limit werden alle Ausführungen zurückgegeben. Mit limit (1–50) kommen genau die neuesten N Ausführungen; bei Bedarf nachfolgende mit after = workout_item_id des letzten Ergebnisses lesen. Ein leeres Array beendet die Liste.',
  search_exercises:
    'Öffentliche und eigene Übungen nach aktuellem oder früherem Namen suchen. Ergebnis ist die aktuelle Versions-ID; keine fremden privaten Übungen. Pagination: after = letzte ID.',
  list_plans:
    'Eigene Trainingspläne mit Revision und Startstatus. Pagination: after = letzte ID.',
  get_plan: 'Eigener Trainingsplan einschließlich Vorgaben und Begründung.',
  create_plan:
    'Zukünftigen Trainingsplan vollständig anlegen. Gewicht/Reps für weight/other Übungen. Termin optional; rationale begründet Vorgaben. request_id als UUID bei Wiederholung beibehalten.',
  update_plan:
    'Noch nicht gestarteten eigenen Plan ersetzen; erwartete revision angeben. Bei Konflikt neu lesen, keine stillen Überschreibungen. request_id bei Wiederholung beibehalten.',
  create_exercise:
    'Private eigene Übung anlegen. request_id bei Wiederholung beibehalten.',
  update_exercise:
    'Neue private Version einer eigenen privaten Übung erzeugen. Gibt neue ID zurück; alte Workouts und Pläne behalten ihre Übungsversion. request_id bei Wiederholung beibehalten.',
  get_next_session:
    'Nächste geplante, noch nicht gestartete Einheit in einem Aufruf: Name/Split, Termin (scheduled_at, overdue wenn die Uhrzeit heute schon vorbei ist), Begründung, Übungen mit Namen und Zielsätzen. Dazu das letzte abgeschlossene Workout (days_ago) und ein gerade laufendes Workout. plan=null, wenn nichts geplant ist.',
  log_workout_feedback:
    'Feedback zu einem abgeschlossenen Workout speichern, z. B. nach der Frage „Wie war das Training?“. Ohne workout_id gilt das zuletzt beendete Workout. mood und energy 1–5 (5 = sehr gut), difficulty 1–10, pain kurz in eigenen Worten (z. B. „Schulter zwickt“), note frei. Nur genannte Felder ändern sich; note wird angehängt. Keine medizinische Interpretation.',
  list_events:
    'Trainingsereignisse (workout_started, workout_finished) aufsteigend nach ID. Ohne after die neuesten limit Ereignisse; zum Abfragen neuer Ereignisse after = höchste bekannte ID. workout_finished enthält Dauer, Sätze, Volumen und neue Bestleistungen (records).',
  get_context:
    'Freiwillige Trainingsbedingungen: verfügbare Zeit, Geräte, zu vermeidende Übungen und eigene Notizen. Keine medizinische Interpretation.',
};
export function toolsFor(scopes: string[]) {
  return Object.entries(toolScopes)
    .filter(([, s]) => scopes.includes(s))
    .map(([name]) => ({
      name,
      description: descriptions[name as Operation],
      inputSchema: jsonSchema(inputs[name as Operation]),
      annotations: {
        readOnlyHint: toolScopes[name as Operation] === 'training.read',
        destructiveHint: false,
        idempotentHint: name !== 'log_workout_feedback',
        openWorldHint: false,
      },
    }));
}
export const rpcSchema = z
  .object({
    jsonrpc: z.literal('2.0'),
    id: z.union([z.string().max(200), z.number().finite()]).optional(),
    method: z.string().max(100),
    params: z.record(z.unknown()).optional(),
  })
  .strict();
