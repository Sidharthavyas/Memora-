//
// schema/dailySummary.js
//
// Provider-neutral Daily Summary request/response contracts.
//

import { z } from 'zod';

const encoder = new TextEncoder();
const timeZonePattern = /^[A-Za-z0-9_+\-/.]+$/;
const datePattern = /^\d{4}-\d{2}-\d{2}$/;

export function utf8Bytes(value) {
  return encoder.encode(String(value)).byteLength;
}

export function createDailySummaryRequestSchema({ maxRequestBytes = 240_000, maxNotes = 300 } = {}) {
  const noteSchema = z.object({
    noteId: z.string().uuid(),
    timestamp: z.string().datetime({ offset: true }),
    text: z.string().min(1).max(200_000)
  });

  return z
    .object({
      date: z.string().regex(datePattern),
      timeZone: z.string().min(1).max(80).regex(timeZonePattern),
      contentHash: z.string().regex(/^[a-f0-9]{64}$/),
      contentRevision: z.number().int().min(1),
      schemaVersion: z.number().int().min(1).max(1).optional(),
      notes: z.array(noteSchema).min(1).max(maxNotes)
    })
    .superRefine((value, ctx) => {
      const total = utf8Bytes(JSON.stringify(value));
      if (total > maxRequestBytes) {
        ctx.addIssue({
          code: z.ZodIssueCode.custom,
          message: 'daily summary payload exceeds configured byte limit'
        });
      }
    });
}

const taskSchema = z.object({
  text: z.string().min(1).max(500),
  priority: z.enum(['none', 'medium', 'high', 'urgent']).optional(),
  due_date: z.string().datetime({ offset: true }).optional(),
  source_note_id: z.string().uuid().optional()
});

const eventSchema = z.object({
  title: z.string().min(1).max(240),
  start: z.string().datetime({ offset: true }),
  duration_minutes: z.number().int().min(0).max(1440).optional(),
  all_day: z.boolean().optional(),
  location: z.string().max(240).optional(),
  notes: z.string().max(1200).optional(),
  source_note_id: z.string().uuid().optional()
});

const noteTitleSchema = z.object({
  note_id: z.string().uuid(),
  title: z.string().min(1).max(72)
});

export const dailySummaryAnalysisSchema = z.object({
  summary: z.string().min(1).max(4_000),
  note_titles: z.array(noteTitleSchema).max(300).optional().default([]),
  key_points: z.array(z.string().min(1).max(600)).max(30).optional().default([]),
  tasks: z.array(taskSchema).max(50).optional().default([]),
  events: z.array(eventSchema).max(50).optional().default([]),
  people: z.array(z.string().min(1).max(120)).max(60).optional().default([]),
  projects: z.array(z.string().min(1).max(120)).max(60).optional().default([]),
  topics: z.array(z.string().min(1).max(120)).max(60).optional().default([]),
  important_points: z.array(z.string().min(1).max(600)).max(40).optional().default([]),
  reflection: z.string().max(2_000).optional().default('')
});

export const dailySummaryResponseJsonSchema = {
  type: 'object',
  properties: {
    summary: { type: 'string' },
    key_points: { type: 'array', items: { type: 'string' } },
    note_titles: {
      type: 'array',
      items: {
        type: 'object',
        properties: {
          note_id: {
            type: 'string',
            description: 'The exact noteId of one supplied note, copied verbatim.'
          },
          title: {
            type: 'string',
            description:
              'A short name for that note in the writer\u2019s own words, at most six words and no trailing punctuation.'
          }
        },
        required: ['note_id', 'title']
      }
    },
    tasks: {
      type: 'array',
      items: {
        type: 'object',
        properties: {
          text: { type: 'string' },
          priority: { type: 'string', enum: ['none', 'medium', 'high', 'urgent'] },
          due_date: {
            type: 'string',
            format: 'date-time',
            description:
              'Full ISO-8601 instant with an explicit offset in the requested time zone, e.g. 2026-09-10T15:00:00+05:30. Never a bare calendar date.'
          },
          source_note_id: {
            type: 'string',
            description: 'The exact noteId of the supplied note this task came from, copied verbatim. Always present.'
          }
        },
        required: ['text', 'source_note_id']
      }
    },
    events: {
      type: 'array',
      items: {
        type: 'object',
        properties: {
          title: { type: 'string' },
          start: {
            type: 'string',
            format: 'date-time',
            description:
              'Full ISO-8601 instant with an explicit offset in the requested time zone, e.g. 2026-09-10T15:00:00+05:30. For an all_day event use 09:00 local. Never a bare calendar date.'
          },
          duration_minutes: { type: 'integer' },
          all_day: { type: 'boolean' },
          location: { type: 'string' },
          notes: { type: 'string' },
          source_note_id: {
            type: 'string',
            description: 'The exact noteId of the supplied note this event came from, copied verbatim. Always present.'
          }
        },
        required: ['title', 'start', 'source_note_id']
      }
    },
    people: { type: 'array', items: { type: 'string' } },
    projects: { type: 'array', items: { type: 'string' } },
    topics: { type: 'array', items: { type: 'string' } },
    important_points: { type: 'array', items: { type: 'string' } },
    reflection: { type: 'string' }
  },
  required: [
    'summary',
    'key_points',
    'note_titles',
    'tasks',
    'events',
    'people',
    'projects',
    'topics',
    'important_points',
    'reflection'
  ]
};

export function noteDateKey(timestamp, timeZone) {
  const date = new Date(timestamp);
  if (Number.isNaN(date.getTime())) return null;
  try {
    const parts = new Intl.DateTimeFormat('en-CA', {
      timeZone,
      year: 'numeric',
      month: '2-digit',
      day: '2-digit'
    }).formatToParts(date);
    const values = Object.fromEntries(parts.map((part) => [part.type, part.value]));
    return `${values.year}-${values.month}-${values.day}`;
  } catch {
    return null;
  }
}

export function notesForRequestedDay(request) {
  return request.notes.filter((note) => noteDateKey(note.timestamp, request.timeZone) === request.date);
}

export function canonicalDailySummaryContent(request) {
  const sorted = [...request.notes].sort((a, b) => {
    const idOrder = a.noteId.localeCompare(b.noteId);
    if (idOrder !== 0) return idOrder;
    return a.timestamp.localeCompare(b.timestamp);
  });

  let canonical = `date:${request.date}\ntimeZone:${request.timeZone}\n`;
  for (const note of sorted) {
    canonical += `note:${note.noteId}\n`;
    canonical += `timestamp:${note.timestamp}\n`;
    canonical += `text-bytes:${utf8Bytes(note.text)}\n`;
    canonical += `${note.text}\n`;
  }
  return canonical;
}

export async function computeDailySummaryHash(request) {
  const bytes = encoder.encode(canonicalDailySummaryContent(request));
  const digest = await crypto.subtle.digest('SHA-256', bytes);
  return [...new Uint8Array(digest)].map((byte) => byte.toString(16).padStart(2, '0')).join('');
}
