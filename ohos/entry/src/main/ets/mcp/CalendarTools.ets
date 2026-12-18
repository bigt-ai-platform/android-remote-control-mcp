import { calendarManager } from '@kit.CalendarKit';
import {
  addProp,
  ArgReader,
  arr,
  bool,
  errorResult,
  freeObject,
  integer,
  JsonSchema,
  messageOf,
  nullValue,
  schemaObject,
  str,
  textContent,
  toToolSchema,
  ToolHandler,
  untrustedTextResult,
} from './ToolTypes';
import { CallToolResult, ToolDefinition } from '../data/Models';
import { appRuntime } from '../data/AppRuntime';

class CalendarMeta {
  displayName: string;
  color: string;
  visible: boolean;

  constructor(displayName: string, color: string, visible: boolean) {
    this.displayName = displayName;
    this.color = color;
    this.visible = visible;
  }
}

interface FoundEvent {
  calendar: calendarManager.Calendar;
  event: calendarManager.Event;
}

function pad2(value: number): string {
  return value < 10 ? `0${value}` : `${value}`;
}

function formatDateOnly(ms: number): string {
  const d = new Date(ms);
  return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())}`;
}

function parseDateOnly(value: string): number {
  const match = /^([0-9]{4})-([0-9]{2})-([0-9]{2})$/.exec(value);
  if (match === null) {
    throw new Error('expected YYYY-MM-DD');
  }
  const year = Number.parseInt(match[1], 10);
  const month = Number.parseInt(match[2], 10);
  const day = Number.parseInt(match[3], 10);
  const date = new Date(year, month - 1, day);
  if (date.getFullYear() !== year || date.getMonth() !== month - 1 || date.getDate() !== day) {
    throw new Error('expected YYYY-MM-DD');
  }
  return date.getTime();
}

function parseIsoTime(value: string, name: string): number {
  if (!/^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}/.test(value)) {
    throw new Error(`${name}: expected an ISO-8601 date-time with offset`);
  }
  const ms = Date.parse(value);
  if (!Number.isFinite(ms)) {
    throw new Error(`${name}: expected an ISO-8601 date-time with offset`);
  }
  return ms;
}

function isoString(ms: number): string {
  return new Date(ms).toISOString();
}

function normalizeColor(color: string): string {
  if (!/^#[0-9A-Fa-f]{6}$/.test(color)) {
    throw new Error('color: expected #RRGGBB');
  }
  return color.toUpperCase();
}

function parseRecurrence(value: string, allDay: boolean): calendarManager.RecurrenceRule {
  let text = value.trim();
  if (text.toUpperCase().startsWith('RRULE:')) {
    text = text.substring(6);
  }
  const pieces = text.split(';');
  let frequency: calendarManager.RecurrenceFrequency | undefined = undefined;
  let interval = 1;
  let count: number | undefined = undefined;
  let expire: number | undefined = undefined;
  for (let i = 0; i < pieces.length; i++) {
    const piece = pieces[i];
    if (piece.length === 0) continue;
    const eq = piece.indexOf('=');
    if (eq <= 0) throw new Error('recurrence: not a valid RRULE');
    const key = piece.substring(0, eq).toUpperCase();
    const val = piece.substring(eq + 1);
    if (key === 'FREQ') {
      if (val === 'YEARLY') frequency = calendarManager.RecurrenceFrequency.YEARLY;
      else if (val === 'MONTHLY') frequency = calendarManager.RecurrenceFrequency.MONTHLY;
      else if (val === 'WEEKLY') frequency = calendarManager.RecurrenceFrequency.WEEKLY;
      else if (val === 'DAILY') frequency = calendarManager.RecurrenceFrequency.DAILY;
      else throw new Error('recurrence: not a valid RRULE (unsupported FREQ)');
    } else if (key === 'INTERVAL') {
      interval = Number.parseInt(val, 10);
      if (!Number.isFinite(interval) || interval < 1) throw new Error('recurrence: not a valid RRULE (INTERVAL)');
    } else if (key === 'COUNT') {
      count = Number.parseInt(val, 10);
      if (!Number.isFinite(count) || count < 1) throw new Error('recurrence: not a valid RRULE (COUNT)');
    } else if (key === 'UNTIL') {
      if (allDay) {
        expire = parseDateOnly(val) + 24 * 60 * 60 * 1000 - 1;
      } else {
        const m = /^([0-9]{4})([0-9]{2})([0-9]{2})T([0-9]{2})([0-9]{2})([0-9]{2})Z$/.exec(val);
        if (m === null) throw new Error('recurrence: not a valid RRULE (UNTIL)');
        expire = Date.UTC(
          Number.parseInt(m[1], 10), Number.parseInt(m[2], 10) - 1, Number.parseInt(m[3], 10),
          Number.parseInt(m[4], 10), Number.parseInt(m[5], 10), Number.parseInt(m[6], 10),
        );
      }
    } else if (key === 'BYDAY' || key === 'BYMONTHDAY' || key === 'BYMONTH' || key === 'BYSETPOS' ||
      key === 'WKST' || key === 'BYHOUR' || key === 'BYMINUTE' || key === 'BYSECOND' ||
      key === 'BYYEARDAY' || key === 'BYWEEKNO') {
      // Supported in RRULE syntax but stored as a simple recurrence on HarmonyOS.
    } else {
      throw new Error('recurrence: not a valid RRULE (unknown key)');
    }
  }
  if (frequency === undefined) {
    throw new Error('recurrence: not a valid RRULE (missing FREQ)');
  }
  if (count !== undefined && expire !== undefined) {
    throw new Error('recurrence: not a valid RRULE (COUNT and UNTIL)');
  }
  const rule: calendarManager.RecurrenceRule = {
    recurrenceFrequency: frequency,
    interval: interval > 1 ? interval : undefined,
    count: count,
    expire: expire,
  };
  return rule;
}

function formatRecurrence(rule: calendarManager.RecurrenceRule | undefined): string | null {
  if (rule === undefined) return null;
  let freq = 'DAILY';
  if (rule.recurrenceFrequency === calendarManager.RecurrenceFrequency.YEARLY) freq = 'YEARLY';
  else if (rule.recurrenceFrequency === calendarManager.RecurrenceFrequency.MONTHLY) freq = 'MONTHLY';
  else if (rule.recurrenceFrequency === calendarManager.RecurrenceFrequency.WEEKLY) freq = 'WEEKLY';
  let result = `FREQ=${freq}`;
  if (rule.interval !== undefined && rule.interval > 1) result += `;INTERVAL=${rule.interval}`;
  if (rule.count !== undefined && rule.count > 0) result += `;COUNT=${rule.count}`;
  if (rule.expire !== undefined && rule.expire > 0) result += `;UNTIL=${isoString(rule.expire).replace(/[-:]/g, '').replace(/\.\d{3}Z$/, 'Z')}`;
  return result;
}

function cloneRule(rule: calendarManager.RecurrenceRule | undefined): calendarManager.RecurrenceRule | undefined {
  if (rule === undefined) return undefined;
  const clone: calendarManager.RecurrenceRule = {
    recurrenceFrequency: rule.recurrenceFrequency,
    expire: rule.expire,
    count: rule.count,
    interval: rule.interval,
    daysOfWeek: rule.daysOfWeek !== undefined ? rule.daysOfWeek.slice() : undefined,
    daysOfMonth: rule.daysOfMonth !== undefined ? rule.daysOfMonth.slice() : undefined,
    monthsOfYear: rule.monthsOfYear !== undefined ? rule.monthsOfYear.slice() : undefined,
    weeksOfMonth: rule.weeksOfMonth !== undefined ? rule.weeksOfMonth.slice() : undefined,
    daysOfYear: rule.daysOfYear !== undefined ? rule.daysOfYear.slice() : undefined,
    excludedDates: rule.excludedDates !== undefined ? rule.excludedDates.slice() : undefined,
  };
  return clone;
}

function cloneEvent(event: calendarManager.Event): calendarManager.Event {
  const clone: calendarManager.Event = {
    type: event.type,
    title: event.title,
    startTime: event.startTime,
    endTime: event.endTime,
    isAllDay: event.isAllDay,
    description: event.description,
  };
  if (event.location !== undefined) clone.location = { location: event.location.location };
  if (event.timeZone !== undefined) clone.timeZone = event.timeZone;
  const rule = cloneRule(event.recurrenceRule);
  if (rule !== undefined) clone.recurrenceRule = rule;
  if (event.reminderTime !== undefined) clone.reminderTime = event.reminderTime.slice();
  if (event.attendee !== undefined) {
    const attendees: Array<calendarManager.Attendee> = [];
    for (let i = 0; i < event.attendee.length; i++) {
      const a = event.attendee[i];
      attendees.push({
        name: a.name,
        email: a.email,
        role: a.role,
        type: a.type,
        status: a.status,
      });
    }
    clone.attendee = attendees;
  }
  return clone;
}

function nextOccurrenceMs(ms: number, rule: calendarManager.RecurrenceRule): number {
  const interval = rule.interval !== undefined && rule.interval > 0 ? rule.interval : 1;
  const date = new Date(ms);
  if (rule.recurrenceFrequency === calendarManager.RecurrenceFrequency.YEARLY) {
    date.setFullYear(date.getFullYear() + interval);
  } else if (rule.recurrenceFrequency === calendarManager.RecurrenceFrequency.MONTHLY) {
    date.setMonth(date.getMonth() + interval);
  } else if (rule.recurrenceFrequency === calendarManager.RecurrenceFrequency.WEEKLY) {
    date.setDate(date.getDate() + 7 * interval);
  } else {
    date.setDate(date.getDate() + interval);
  }
  return date.getTime();
}

function occurrenceIndexOf(event: calendarManager.Event, occurrenceMs: number): number {
  const rule = event.recurrenceRule;
  if (rule === undefined) {
    return occurrenceMs === event.startTime ? 0 : -1;
  }
  if (occurrenceMs < event.startTime) return -1;
  if (rule.expire !== undefined && rule.expire > 0 && occurrenceMs > rule.expire) return -1;
  let current = event.startTime;
  let index = 0;
  let guard = 0;
  while (current < occurrenceMs && guard < 100000) {
    current = nextOccurrenceMs(current, rule);
    index += 1;
    guard += 1;
  }
  if (current !== occurrenceMs) return -1;
  if (rule.count !== undefined && rule.count > 0 && index >= rule.count) return -1;
  return index;
}

function cutRuleBefore(rule: calendarManager.RecurrenceRule, occurrenceMs: number): calendarManager.RecurrenceRule {
  const cut = cloneRule(rule) ?? { recurrenceFrequency: calendarManager.RecurrenceFrequency.DAILY };
  cut.expire = occurrenceMs - 1;
  cut.count = undefined;
  if (cut.excludedDates !== undefined) {
    cut.excludedDates = cut.excludedDates.filter((value: number) => value < occurrenceMs);
  }
  return cut;
}

function ruleFromOccurrence(rule: calendarManager.RecurrenceRule, index: number, occurrenceMs: number): calendarManager.RecurrenceRule {
  const next = cloneRule(rule) ?? { recurrenceFrequency: calendarManager.RecurrenceFrequency.DAILY };
  if (next.count !== undefined && next.count > 0) {
    next.count = Math.max(1, next.count - index);
  }
  if (next.excludedDates !== undefined) {
    next.excludedDates = next.excludedDates.filter((value: number) => value >= occurrenceMs);
  }
  return next;
}

export class CalendarTools {
  private readonly meta: Map<number, CalendarMeta> = new Map();
  private nextLocalCalendarId: number = 800000;
  private readonly eventsCache: Map<number, calendarManager.Event> = new Map();

  register(handlers: Array<ToolHandler>): void {
    const listCalSchema = schemaObject();
    addProp(listCalSchema, 'include_hidden', bool('Also list hidden calendars.'), false);
    this.addTool(handlers, 'list_calendars', 'Lists the calendars.', listCalSchema, async (args) => {
      const reader = new ArgReader(args);
      const includeHidden = reader.optionalBool('include_hidden', false);
      const manager = calendarManager.getCalendarManager(appRuntime.requireContext());
      let calendars: Array<calendarManager.Calendar>;
      try {
        calendars = await manager.getAllCalendars();
      } catch (error) {
        throw this.mapError(error as Object, 'read');
      }
      const result: Array<Object> = [];
      for (let i = 0; i < calendars.length; i++) {
        const cal = calendars[i];
        const meta = this.metaFor(cal);
        if (!includeHidden && !meta.visible) continue;
        const account = cal.getAccount();
        const local = account.type === calendarManager.CalendarType.LOCAL;
        const item: Record<string, Object> = {};
        item['calendar_id'] = cal.id;
        item['display_name'] = meta.displayName;
        item['account_name'] = account.name;
        item['account_type'] = account.type;
        item['local'] = local;
        item['writable'] = true;
        item['visible'] = meta.visible;
        item['primary'] = i === 0;
        item['color'] = meta.color as Object;
        result.push(item as Object);
      }
      return untrustedTextResult(JSON.stringify({ calendars: result }));
    });

    const createCalSchema = schemaObject();
    addProp(createCalSchema, 'display_name', str('Calendar display name.'), true);
    addProp(createCalSchema, 'idempotency_key', str('Idempotency key.'), true);
    addProp(createCalSchema, 'color', str('Color as #RRGGBB.'), false);
    this.addTool(handlers, 'create_calendar', 'Creates a local calendar.', createCalSchema, async (args) => {
      const reader = new ArgReader(args);
      const displayName = reader.requireString('display_name').trim();
      if (displayName.length === 0) throw new Error('display_name: must not be blank');
      const key = reader.requireString('idempotency_key');
      this.validateIdempotencyKey(key);
      const color = normalizeColor(reader.optionalString('color', '#039BE5'));
      const fingerprint = JSON.stringify(args);
      const cached = this.checkIdempotency(key, fingerprint);
      if (cached !== undefined) return textContent(cached);
      const manager = calendarManager.getCalendarManager(appRuntime.requireContext());
      let cal: calendarManager.Calendar;
      try {
        const account: calendarManager.CalendarAccount = {
          name: 'MobileMCP',
          type: calendarManager.CalendarType.LOCAL,
          displayName,
        };
        cal = await manager.createCalendar(account);
        try {
          await cal.setConfig({ color, enableReminder: true });
        } catch (error) {
          // Color is optional.
        }
      } catch (error) {
        throw this.mapError(error as Object, 'write');
      }
      this.meta.set(cal.id, new CalendarMeta(displayName, color, true));
      const result: Record<string, Object> = {};
      result['calendar_id'] = cal.id;
      const json = JSON.stringify(result);
      appRuntime.rememberIdempotency(key, fingerprint, json);
      return textContent(json);
    });

    const updateCalSchema = schemaObject();
    addProp(updateCalSchema, 'calendar_id', integer('Calendar id.'), true);
    addProp(updateCalSchema, 'display_name', str('New display name.'), false);
    addProp(updateCalSchema, 'color', str('New color.'), false);
    addProp(updateCalSchema, 'visible', bool('Whether visible.'), false);
    this.addTool(handlers, 'update_calendar', 'Updates calendar display name, color or visibility.', updateCalSchema, async (args) => {
      const reader = new ArgReader(args);
      const calendarId = reader.requireInt('calendar_id');
      const hasDisplay = reader.has('display_name');
      const hasColor = reader.has('color');
      const hasVisible = reader.has('visible');
      if (!hasDisplay && !hasColor && !hasVisible) {
        throw new Error('at least one of display_name, color or visible is required');
      }
      const cal = await this.findCalendar(calendarId);
      if (cal === undefined) throw new Error('calendar_id not found');
      const meta = this.metaFor(cal);
      if (hasDisplay) {
        const name = reader.requireString('display_name').trim();
        if (name.length === 0) throw new Error('display_name: must not be blank');
        if (!this.isLocal(cal)) throw new Error('Only calendars on the phone can be renamed, recolored or deleted');
        meta.displayName = name;
      }
      if (hasColor) {
        const color = normalizeColor(reader.requireString('color'));
        if (!this.isLocal(cal)) throw new Error('Only calendars on the phone can be renamed, recolored or deleted');
        meta.color = color;
        try {
          await cal.setConfig({ color, enableReminder: true });
        } catch (error) {
          throw this.mapError(error as Object, 'write');
        }
      }
      if (hasVisible) {
        meta.visible = reader.requireBool('visible');
      }
      const result: Record<string, Object> = {};
      result['calendar_id'] = calendarId;
      return textContent(JSON.stringify(result));
    });

    const deleteCalSchema = schemaObject();
    addProp(deleteCalSchema, 'calendar_id', integer('Calendar id.'), true);
    addProp(deleteCalSchema, 'confirm', bool('Must be true.'), true);
    this.addTool(handlers, 'delete_calendar', 'Deletes a local calendar and its events.', deleteCalSchema, async (args) => {
      const reader = new ArgReader(args);
      const calendarId = reader.requireInt('calendar_id');
      if (args['confirm'] !== true) throw new Error('confirm: must be true, set ONLY after the user explicitly asked for this');
      const cal = await this.findCalendar(calendarId);
      if (cal === undefined) throw new Error('calendar_id not found');
      if (!this.isLocal(cal)) throw new Error('Only calendars on the phone can be renamed, recolored or deleted');
      try {
        await calendarManager.getCalendarManager(appRuntime.requireContext()).deleteCalendar(cal);
      } catch (error) {
        throw this.mapError(error as Object, 'write');
      }
      this.meta.delete(calendarId);
      const result: Record<string, Object> = {};
      result['deleted_calendar_id'] = calendarId;
      return textContent(JSON.stringify(result));
    });

    this.registerSearchEvents(handlers);
    this.registerGetEvent(handlers);
    this.registerCreateEvent(handlers);
    this.registerUpdateEvent(handlers);
    this.registerDeleteEvent(handlers);
    this.registerRespondEvent(handlers);
  }

  private registerSearchEvents(handlers: Array<ToolHandler>): void {
    const schema = schemaObject();
    addProp(schema, 'from', str('Included ISO 8601 start.'), false);
    addProp(schema, 'to', str('Excluded ISO 8601 end.'), false);
    addProp(schema, 'query', str('Text to search for.'), false);
    addProp(schema, 'calendar_ids', arr(integer(), 'Calendars to search.'), false);
    addProp(schema, 'include_hidden_calendars', bool('Also search hidden calendars.'), false);
    addProp(schema, 'limit', integer('Occurrences per page.', 1, 200), false);
    addProp(schema, 'offset', integer('Occurrences to skip.', 0), false);
    this.addTool(handlers, 'search_calendar_events', 'Finds calendar occurrences in a time window.', schema, async (args) => {
      const reader = new ArgReader(args);
      const now = Date.now();
      const from = reader.has('from') ? parseIsoTime(reader.requireString('from'), 'from') : now;
      const to = reader.has('to') ? parseIsoTime(reader.requireString('to'), 'to') : from + 7 * 24 * 60 * 60 * 1000;
      if (to <= from) throw new Error('to: must be after from');
      if (to - from > 366 * 24 * 60 * 60 * 1000) throw new Error('to: must be at most 366 days after from');
      const query = reader.optionalString('query', '').trim().toLowerCase();
      const calendarIds = reader.has('calendar_ids') ? reader.requireIntArray('calendar_ids') : [];
      const includeHidden = reader.optionalBool('include_hidden_calendars', false);
      const limit = reader.optionalInt('limit', 50);
      const offset = reader.optionalInt('offset', 0);
      if (limit < 1 || limit > 200) throw new Error('limit: must be between 1 and 200');
      if (offset < 0) throw new Error('offset: must be 0 or more');
      const manager = calendarManager.getCalendarManager(appRuntime.requireContext());
      let calendars: Array<calendarManager.Calendar>;
      try {
        calendars = await manager.getAllCalendars();
      } catch (error) {
        throw this.mapError(error as Object, 'read');
      }
      const occurrences: Array<Record<string, Object>> = [];
      for (let i = 0; i < calendars.length; i++) {
        const cal = calendars[i];
        if (calendarIds.length > 0 && !calendarIds.includes(cal.id)) continue;
        if (!includeHidden && !this.metaFor(cal).visible) continue;
        let events: Array<calendarManager.Event>;
        try {
          const keys: Array<keyof calendarManager.Event> = [
            'id', 'title', 'description', 'location', 'startTime', 'endTime', 'isAllDay', 'timeZone',
            'recurrenceRule', 'instanceStartTime', 'instanceEndTime', 'attendee', 'reminderTime',
          ];
          events = await cal.queryEventInstances(from, to, undefined, keys);
        } catch (error) {
          continue;
        }
        for (let j = 0; j < events.length; j++) {
          const event = events[j];
          const startMs = event.instanceStartTime !== undefined ? event.instanceStartTime : event.startTime;
          const endMs = event.instanceEndTime !== undefined ? event.instanceEndTime : event.endTime;
          if (startMs === undefined || endMs === undefined) continue;
          if (endMs <= from || startMs >= to) continue;
          if (query.length > 0) {
            const haystack = `${event.title ?? ''} ${event.description ?? ''} ${event.location?.location ?? ''}`.toLowerCase();
            if (!haystack.includes(query)) continue;
          }
          const repeating = event.recurrenceRule !== undefined;
          const item: Record<string, Object> = {};
          item['event_id'] = event.id ?? 0;
          item['occurrence_id'] = repeating ? startMs as Object : nullValue();
          item['calendar_id'] = cal.id;
          item['title'] = event.title ?? '';
          const locationVal = event.location?.location;
          item['location'] = locationVal !== undefined && locationVal.length > 0 ? locationVal as Object : nullValue();
          item['all_day'] = event.isAllDay === true;
          if (event.isAllDay === true) {
            item['start_date'] = formatDateOnly(startMs);
            item['end_date'] = formatDateOnly(endMs - 1);
          } else {
            item['start'] = isoString(startMs);
            item['end'] = isoString(endMs);
          }
          item['repeating'] = repeating;
          item['status'] = 'confirmed';
          occurrences.push(item);
        }
      }
      occurrences.sort((a: Record<string, Object>, b: Record<string, Object>) => {
        const as = typeof a['start'] === 'string' ? Date.parse(a['start'] as string) : parseDateOnly(a['start_date'] as string);
        const bs = typeof b['start'] === 'string' ? Date.parse(b['start'] as string) : parseDateOnly(b['start_date'] as string);
        if (as !== bs) return as - bs;
        const ae = a['event_id'] as number;
        const be = b['event_id'] as number;
        return ae - be;
      });
      const total = occurrences.length;
      const start = Math.min(offset, total);
      const end = Math.min(start + limit, total);
      const page: Array<Object> = [];
      for (let i = start; i < end; i++) page.push(occurrences[i] as Object);
      const result: Record<string, Object> = {};
      result['events'] = page;
      result['total'] = total;
      result['offset'] = offset;
      result['has_more'] = end < total;
      return untrustedTextResult(JSON.stringify(result));
    });
  }

  private registerGetEvent(handlers: Array<ToolHandler>): void {
    const schema = schemaObject();
    addProp(schema, 'event_id', integer('Event id.'), true);
    this.addTool(handlers, 'get_calendar_event', 'Returns full details of a calendar event.', schema, async (args) => {
      const reader = new ArgReader(args);
      const eventId = reader.requireInt('event_id');
      const found = await this.findEvent(eventId);
      if (found === undefined) throw new Error('event_id not found');
      const event = found.event;
      const record: Record<string, Object> = {};
      record['event_id'] = eventId;
      record['calendar_id'] = found.calendar.id;
      record['title'] = event.title ?? '';
      record['description'] = event.description ?? '';
      record['location'] = event.location?.location ?? '';
      record['all_day'] = event.isAllDay === true;
      if (event.isAllDay === true) {
        record['start_date'] = formatDateOnly(event.startTime);
        record['end_date'] = formatDateOnly(event.endTime - 1);
      } else {
        record['start'] = isoString(event.startTime);
        record['end'] = isoString(event.endTime);
      }
      record['time_zone'] = event.timeZone ?? '';
      record['recurrence'] = formatRecurrence(event.recurrenceRule) as Object;
      record['original_event_id'] = nullValue();
      record['occurrence_id'] = nullValue();
      record['status'] = 'confirmed';
      record['availability'] = 'busy';
      record['access'] = 'default';
      record['organizer'] = nullValue();
      record['self_status'] = nullValue();
      const attendees: Array<Object> = [];
      const attendeeList = event.attendee ?? [];
      for (let i = 0; i < attendeeList.length; i++) {
        const a = attendeeList[i];
        const item: Record<string, Object> = {};
        item['attendee_id'] = i + 1;
        item['name'] = a.name;
        item['email'] = a.email;
        item['relationship'] = a.role === calendarManager.AttendeeRole.ORGANIZER ? 'organizer' : 'attendee';
        item['type'] = a.type === calendarManager.AttendeeType.OPTIONAL ? 'optional' : a.type === calendarManager.AttendeeType.RESOURCE ? 'resource' : 'required';
        item['status'] = a.status === calendarManager.AttendeeStatus.ACCEPTED ? 'accepted' : a.status === calendarManager.AttendeeStatus.DECLINED ? 'declined' : a.status === calendarManager.AttendeeStatus.TENTATIVE ? 'tentative' : a.status === calendarManager.AttendeeStatus.UNRESPONSIVE ? 'invited' : 'none';
        attendees.push(item as Object);
      }
      record['attendees'] = attendees;
      const reminders: Array<Object> = [];
      const reminderTimes = event.reminderTime ?? [];
      for (let i = 0; i < reminderTimes.length; i++) {
        const item: Record<string, Object> = {};
        item['reminder_id'] = i + 1;
        item['minutes'] = reminderTimes[i];
        item['method'] = 'alert';
        reminders.push(item as Object);
      }
      record['reminders'] = reminders;
      return untrustedTextResult(JSON.stringify(record));
    });
  }

  private registerCreateEvent(handlers: Array<ToolHandler>): void {
    const schema = schemaObject();
    addProp(schema, 'calendar_id', integer('Writable calendar id.'), true);
    addProp(schema, 'idempotency_key', str('Idempotency key.'), true);
    addProp(schema, 'title', str('Event title.'), true);
    addProp(schema, 'start', str('ISO 8601 start.'), false);
    addProp(schema, 'end', str('ISO 8601 end.'), false);
    addProp(schema, 'time_zone', str('IANA time zone.'), false);
    addProp(schema, 'all_day', bool('All-day event.'), false);
    addProp(schema, 'start_date', str('Start date YYYY-MM-DD.'), false);
    addProp(schema, 'end_date', str('End date YYYY-MM-DD.'), false);
    addProp(schema, 'description', str('Description.'), false);
    addProp(schema, 'location', str('Location.'), false);
    addProp(schema, 'recurrence', str('RRULE.'), false);
    addProp(schema, 'availability', str('Availability.', ['busy', 'free', 'tentative']), false);
    addProp(schema, 'access', str('Access.', ['default', 'confidential', 'private', 'public']), false);
    addProp(schema, 'attendees', arr(freeObject(), 'Attendees.'), false);
    addProp(schema, 'reminders', arr(freeObject(), 'Reminders.'), false);
    this.addTool(handlers, 'create_calendar_event', 'Creates a timed or all-day event.', schema, async (args) => {
      const reader = new ArgReader(args);
      const calendarId = reader.requireInt('calendar_id');
      const key = reader.requireString('idempotency_key');
      this.validateIdempotencyKey(key);
      const title = reader.requireString('title');
      if (title.trim().length === 0) throw new Error('title: must not be blank');
      const fingerprint = JSON.stringify(args);
      const cached = this.checkIdempotency(key, fingerprint);
      if (cached !== undefined) return textContent(cached);
      const cal = await this.findCalendar(calendarId);
      if (cal === undefined) throw new Error('calendar_id not found');
      const allDay = reader.optionalBool('all_day', false);
      const hasStart = reader.has('start');
      const hasEnd = reader.has('end');
      const hasTz = reader.has('time_zone');
      const hasStartDate = reader.has('start_date');
      const hasEndDate = reader.has('end_date');
      if (allDay && (hasStart || hasEnd || hasTz)) {
        throw new Error('start/end/time_zone cannot be used with all_day');
      }
      if (!allDay && (hasStartDate || hasEndDate)) {
        throw new Error('start_date/end_date require all_day');
      }
      let startTime = 0;
      let endTime = 0;
      let timeZone = '';
      if (allDay) {
        if (!hasStartDate) throw new Error('start_date: required for an all-day event');
        const startDate = reader.requireString('start_date');
        const startMs = parseDateOnly(startDate);
        const endDate = hasEndDate ? reader.requireString('end_date') : startDate;
        const endMs = parseDateOnly(endDate);
        if (endMs < startMs) throw new Error('end_date: cannot come before start_date');
        startTime = startMs;
        endTime = endMs;
      } else {
        if (!hasStart || !hasEnd) throw new Error('start and end are required');
        startTime = parseIsoTime(reader.requireString('start'), 'start');
        endTime = parseIsoTime(reader.requireString('end'), 'end');
        if (endTime <= startTime) throw new Error('end: must be after start');
        timeZone = reader.optionalString('time_zone', '');
      }
      const event: calendarManager.Event = {
        type: calendarManager.EventType.NORMAL,
        title,
        startTime,
        endTime,
        isAllDay: allDay,
        description: reader.optionalString('description', ''),
      };
      const location = reader.optionalString('location', '');
      if (location.length > 0) {
        event.location = { location };
      }
      if (timeZone.length > 0) {
        event.timeZone = timeZone;
      }
      if (reader.has('recurrence')) {
        event.recurrenceRule = parseRecurrence(reader.requireString('recurrence'), allDay);
      }
      if (reader.has('reminders')) {
        const reminders = reader.requireArray('reminders');
        const minutes: Array<number> = [];
        for (let i = 0; i < reminders.length; i++) {
          const r = reminders[i] as Record<string, Object>;
          const m = r['minutes'];
          if (typeof m !== 'number' || m < 0) throw new Error(`reminders[${i}].minutes: must be 0 or more`);
          minutes.push(m as number);
        }
        if (minutes.length > 0) event.reminderTime = minutes;
      }
      if (reader.has('attendees')) {
        const attendeeArgs = reader.requireArray('attendees');
        const attendees: Array<calendarManager.Attendee> = [];
        for (let i = 0; i < attendeeArgs.length; i++) {
          const a = attendeeArgs[i] as Record<string, Object>;
          const email = typeof a['email'] === 'string' ? a['email'] as string : '';
          if (email.trim().length === 0) throw new Error(`attendees[${i}].email: required`);
          const name = typeof a['name'] === 'string' ? a['name'] as string : '';
          const typeVal = typeof a['type'] === 'string' ? a['type'] as string : 'required';
          const attendee: calendarManager.Attendee = {
            name,
            email,
            role: calendarManager.AttendeeRole.PARTICIPANT,
            type: typeVal === 'optional' ? calendarManager.AttendeeType.OPTIONAL : typeVal === 'resource' ? calendarManager.AttendeeType.RESOURCE : calendarManager.AttendeeType.REQUIRED,
          };
          attendees.push(attendee);
        }
        if (attendees.length > 0) event.attendee = attendees;
      }
      let eventId: number;
      try {
        eventId = await cal.addEvent(event);
      } catch (error) {
        throw this.mapError(error as Object, 'write');
      }
      const result: Record<string, Object> = {};
      result['event_id'] = eventId;
      const json = JSON.stringify(result);
      appRuntime.rememberIdempotency(key, fingerprint, json);
      return textContent(json);
    });
  }

  private applyOperations(
    event: calendarManager.Event,
    ops: Array<Object>,
    addedAttendees: Array<Object>,
    addedReminders: Array<Object>,
  ): void {
    for (let i = 0; i < ops.length; i++) {
      const op = ops[i] as Record<string, Object>;
      const kind = typeof op['op'] === 'string' ? op['op'] as string : '';
      if (kind === 'set_title') {
        const title = typeof op['title'] === 'string' ? op['title'] as string : '';
        if (title.trim().length === 0) throw new Error(`operations[${i}].title: must not be blank`);
        event.title = title;
      } else if (kind === 'set_description') {
        event.description = typeof op['text'] === 'string' ? op['text'] as string : '';
      } else if (kind === 'set_location') {
        const text = typeof op['text'] === 'string' ? op['text'] as string : '';
        event.location = text.length > 0 ? { location: text } : undefined;
      } else if (kind === 'set_time') {
        const allDay = event.isAllDay === true;
        if (allDay) {
          const startDate = typeof op['start_date'] === 'string' ? op['start_date'] as string : '';
          if (startDate.length === 0) throw new Error(`operations[${i}].start_date: required`);
          const endDate = typeof op['end_date'] === 'string' ? op['end_date'] as string : startDate;
          const startMs = parseDateOnly(startDate);
          const endMs = parseDateOnly(endDate);
          if (endMs < startMs) throw new Error(`operations[${i}].end_date: cannot come before start_date`);
          event.startTime = startMs;
          event.endTime = endMs;
        } else {
          const start = typeof op['start'] === 'string' ? op['start'] as string : '';
          const end = typeof op['end'] === 'string' ? op['end'] as string : '';
          const startMs = parseIsoTime(start, `operations[${i}].start`);
          const endMs = parseIsoTime(end, `operations[${i}].end`);
          if (endMs <= startMs) throw new Error(`operations[${i}].end: must be after start`);
          event.startTime = startMs;
          event.endTime = endMs;
        }
      } else if (kind === 'set_recurrence') {
        if (op['recurrence'] === null) {
          event.recurrenceRule = undefined;
        } else if (typeof op['recurrence'] === 'string') {
          event.recurrenceRule = parseRecurrence(op['recurrence'] as string, event.isAllDay === true);
        } else {
          throw new Error(`operations[${i}].recurrence: expected a string or null`);
        }
      } else if (kind === 'add_attendee') {
        const email = typeof op['email'] === 'string' ? op['email'] as string : '';
        if (email.trim().length === 0) throw new Error(`operations[${i}].email: required`);
        const attendees = event.attendee ?? [];
        const typeVal = typeof op['type'] === 'string' ? op['type'] as string : 'required';
        attendees.push({
          name: typeof op['name'] === 'string' ? op['name'] as string : '',
          email,
          role: calendarManager.AttendeeRole.PARTICIPANT,
          type: typeVal === 'optional' ? calendarManager.AttendeeType.OPTIONAL : typeVal === 'resource' ? calendarManager.AttendeeType.RESOURCE : calendarManager.AttendeeType.REQUIRED,
        });
        event.attendee = attendees;
        addedAttendees.push(attendees.length);
      } else if (kind === 'remove_attendee') {
        const attendeeId = op['attendee_id'];
        if (typeof attendeeId === 'number' && event.attendee !== undefined) {
          const index = (attendeeId as number) - 1;
          if (index < 0 || index >= event.attendee.length) throw new Error(`operations[${i}].attendee_id: not found`);
          event.attendee.splice(index, 1);
        }
      } else if (kind === 'add_reminder') {
        const minutes = op['minutes'];
        if (typeof minutes !== 'number' || minutes < 0) throw new Error(`operations[${i}].minutes: must be 0 or more`);
        const reminders = event.reminderTime ?? [];
        reminders.push(minutes as number);
        event.reminderTime = reminders;
        addedReminders.push(reminders.length);
      } else if (kind === 'remove_reminder') {
        const reminderId = op['reminder_id'];
        if (typeof reminderId === 'number' && event.reminderTime !== undefined) {
          const index = (reminderId as number) - 1;
          if (index < 0 || index >= event.reminderTime.length) throw new Error(`operations[${i}].reminder_id: not found`);
          event.reminderTime.splice(index, 1);
        }
      } else if (kind === 'set_availability' || kind === 'set_access') {
        // Accepted for parity; HarmonyOS exposes no direct event field.
      } else {
        throw new Error(`operations[${i}]: unknown operation`);
      }
    }
  }

  private validateScope(
    event: calendarManager.Event,
    scope: string,
    occurrence: number | undefined,
  ): string {
    const repeating = event.recurrenceRule !== undefined;
    if (!repeating) {
      if (scope.length > 0) throw new Error('scope: only for repeating events');
      if (occurrence !== undefined) throw new Error('occurrence_id: only for repeating events');
      return 'single';
    }
    if (scope.length === 0) throw new Error('scope: required for a repeating event: this, this_and_following or all');
    if (scope !== 'this' && scope !== 'this_and_following' && scope !== 'all') {
      throw new Error('scope: must be this, this_and_following or all');
    }
    if ((scope === 'this' || scope === 'this_and_following') && occurrence === undefined) {
      throw new Error(`occurrence_id: required with scope ${scope}`);
    }
    if (occurrence !== undefined && occurrenceIndexOf(event, occurrence) < 0) {
      throw new Error('occurrence_id: not an occurrence of the event');
    }
    if (scope === 'this_and_following' && occurrence === event.startTime) {
      return 'all';
    }
    return scope;
  }

  private registerUpdateEvent(handlers: Array<ToolHandler>): void {
    const schema = schemaObject();
    addProp(schema, 'event_id', integer('Event id.'), true);
    addProp(schema, 'idempotency_key', str('Idempotency key.'), true);
    addProp(schema, 'operations', arr(freeObject(), 'Operations.', 1), true);
    addProp(schema, 'scope', str('Scope for repeating events.', ['this', 'this_and_following', 'all']), false);
    addProp(schema, 'occurrence_id', integer('Occurrence id.'), false);
    this.addTool(handlers, 'update_calendar_event', 'Changes an event with a list of operations.', schema, async (args) => {
      const reader = new ArgReader(args);
      const eventId = reader.requireInt('event_id');
      const key = reader.requireString('idempotency_key');
      this.validateIdempotencyKey(key);
      const operations = reader.requireArray('operations');
      if (operations.length === 0) throw new Error('operations: must not be empty');
      const scope = reader.optionalString('scope', '');
      const occurrence = reader.optionalIntOrUndefined('occurrence_id');
      const fingerprint = JSON.stringify(args);
      const cached = this.checkIdempotency(key, fingerprint);
      if (cached !== undefined) return textContent(cached);
      const found = await this.findEvent(eventId);
      if (found === undefined) throw new Error('event_id not found');
      const event = found.event;
      const effectiveScope = this.validateScope(event, scope, occurrence);
      const addedAttendees: Array<Object> = [];
      const addedReminders: Array<Object> = [];
      let resultEventId = eventId;

      if (effectiveScope === 'single' || effectiveScope === 'all') {
        this.applyOperations(event, operations, addedAttendees, addedReminders);
        try {
          await found.calendar.updateEvent(event);
        } catch (error) {
          throw this.mapError(error as Object, 'write');
        }
      } else if (effectiveScope === 'this_and_following') {
        const occurrenceMs = occurrence as number;
        const originalRule = event.recurrenceRule as calendarManager.RecurrenceRule;
        const index = occurrenceIndexOf(event, occurrenceMs);
        const nextEvent = cloneEvent(event);
        const duration = event.endTime - event.startTime;
        nextEvent.startTime = occurrenceMs;
        nextEvent.endTime = occurrenceMs + duration;
        nextEvent.recurrenceRule = ruleFromOccurrence(originalRule, index, occurrenceMs);
        this.applyOperations(nextEvent, operations, addedAttendees, addedReminders);
        const before = event.startTime;
        event.recurrenceRule = cutRuleBefore(originalRule, occurrenceMs);
        if (event.endTime > occurrenceMs && event.startTime < occurrenceMs) {
          // Keep the series start and duration; only the recurrence rule controls the split point.
        }
        if (before >= occurrenceMs) {
          throw new Error('occurrence_id: not an occurrence of the event');
        }
        try {
          await found.calendar.updateEvent(event);
        } catch (error) {
          throw this.mapError(error as Object, 'write');
        }
        try {
          resultEventId = await found.calendar.addEvent(nextEvent);
        } catch (error) {
          throw this.mapError(error as Object, 'write');
        }
      } else {
        // scope === 'this': exclude the occurrence from the series and add a single event for it.
        const occurrenceMs = occurrence as number;
        const originalRule = event.recurrenceRule as calendarManager.RecurrenceRule;
        const excluded = originalRule.excludedDates !== undefined ? originalRule.excludedDates.slice() : [];
        if (!excluded.includes(occurrenceMs)) excluded.push(occurrenceMs);
        const updatedRule = cloneRule(originalRule) ?? { recurrenceFrequency: calendarManager.RecurrenceFrequency.DAILY };
        updatedRule.excludedDates = excluded;
        event.recurrenceRule = updatedRule;
        const single = cloneEvent(event);
        single.recurrenceRule = undefined;
        const duration = event.endTime - event.startTime;
        single.startTime = occurrenceMs;
        single.endTime = occurrenceMs + duration;
        this.applyOperations(single, operations, addedAttendees, addedReminders);
        try {
          await found.calendar.updateEvent(event);
        } catch (error) {
          throw this.mapError(error as Object, 'write');
        }
        try {
          resultEventId = await found.calendar.addEvent(single);
        } catch (error) {
          throw this.mapError(error as Object, 'write');
        }
      }
      const result: Record<string, Object> = {};
      result['event_id'] = resultEventId;
      result['added_attendee_ids'] = addedAttendees;
      result['added_reminder_ids'] = addedReminders;
      if (effectiveScope === 'this' && occurrence !== undefined) {
        result['occurrence_id'] = occurrence;
      }
      const json = JSON.stringify(result);
      appRuntime.rememberIdempotency(key, fingerprint, json);
      return textContent(json);
    });
  }

  private registerDeleteEvent(handlers: Array<ToolHandler>): void {
    const schema = schemaObject();
    addProp(schema, 'event_id', integer('Event id.'), true);
    addProp(schema, 'confirm', bool('Must be true.'), true);
    addProp(schema, 'scope', str('Scope for repeating events.', ['this', 'this_and_following', 'all']), false);
    addProp(schema, 'occurrence_id', integer('Occurrence id.'), false);
    this.addTool(handlers, 'delete_calendar_event', 'Deletes a calendar event.', schema, async (args) => {
      const reader = new ArgReader(args);
      const eventId = reader.requireInt('event_id');
      if (args['confirm'] !== true) throw new Error('confirm: must be true, set ONLY after the user explicitly asked for this');
      const scope = reader.optionalString('scope', '');
      const occurrence = reader.optionalIntOrUndefined('occurrence_id');
      const found = await this.findEvent(eventId);
      if (found === undefined) throw new Error('event_id not found');
      const event = found.event;
      const effectiveScope = this.validateScope(event, scope, occurrence);
      try {
        if (effectiveScope === 'this' && occurrence !== undefined) {
          const rule = event.recurrenceRule as calendarManager.RecurrenceRule;
          const excluded = rule.excludedDates !== undefined ? rule.excludedDates.slice() : [];
          if (!excluded.includes(occurrence)) excluded.push(occurrence);
          const updatedRule = cloneRule(rule) ?? { recurrenceFrequency: calendarManager.RecurrenceFrequency.DAILY };
          updatedRule.excludedDates = excluded;
          event.recurrenceRule = updatedRule;
          await found.calendar.updateEvent(event);
        } else if (effectiveScope === 'this_and_following' && occurrence !== undefined && occurrence !== event.startTime) {
          event.recurrenceRule = cutRuleBefore(event.recurrenceRule as calendarManager.RecurrenceRule, occurrence);
          await found.calendar.updateEvent(event);
        } else {
          await found.calendar.deleteEvent(eventId);
        }
      } catch (error) {
        throw this.mapError(error as Object, 'write');
      }
      const result: Record<string, Object> = {};
      result['deleted_event_id'] = eventId;
      if (effectiveScope === 'this' && occurrence !== undefined) {
        result['occurrence_id'] = occurrence;
      }
      return textContent(JSON.stringify(result));
    });
  }

  private registerRespondEvent(handlers: Array<ToolHandler>): void {
    const schema = schemaObject();
    addProp(schema, 'event_id', integer('Event id.'), true);
    addProp(schema, 'response', str('Response.', ['accepted', 'declined', 'tentative']), true);
    addProp(schema, 'idempotency_key', str('Idempotency key.'), true);
    addProp(schema, 'scope', str('Scope.', ['this', 'all']), false);
    addProp(schema, 'occurrence_id', integer('Occurrence id.'), false);
    this.addTool(handlers, 'respond_to_calendar_event', 'Answers an event as the owner of its calendar.', schema, async (args) => {
      const reader = new ArgReader(args);
      const eventId = reader.requireInt('event_id');
      const response = reader.requireString('response');
      if (response !== 'accepted' && response !== 'declined' && response !== 'tentative') {
        throw new Error('response: must be accepted, declined or tentative');
      }
      const key = reader.requireString('idempotency_key');
      this.validateIdempotencyKey(key);
      const scope = reader.optionalString('scope', '');
      if (scope === 'this_and_following') throw new Error('scope: this_and_following is not supported');
      const occurrence = reader.optionalIntOrUndefined('occurrence_id');
      const fingerprint = JSON.stringify(args);
      const cached = this.checkIdempotency(key, fingerprint);
      if (cached !== undefined) return textContent(cached);
      const found = await this.findEvent(eventId);
      if (found === undefined) throw new Error('event_id not found');
      const event = found.event;
      const repeating = event.recurrenceRule !== undefined;
      if (!repeating) {
        if (scope.length > 0) throw new Error('scope: only for repeating events');
        if (occurrence !== undefined) throw new Error('occurrence_id: only for repeating events');
      } else {
        if (scope.length === 0) throw new Error('scope: required for a repeating event: this or all');
        if (scope !== 'this' && scope !== 'all') throw new Error('scope: must be this or all');
        if (scope === 'this' && occurrence === undefined) {
          throw new Error('occurrence_id: required with scope this');
        }
        if (occurrence !== undefined && occurrenceIndexOf(event, occurrence) < 0) {
          throw new Error('occurrence_id: not an occurrence of the event');
        }
      }
      const status = response === 'accepted'
        ? calendarManager.AttendeeStatus.ACCEPTED
        : response === 'declined'
          ? calendarManager.AttendeeStatus.DECLINED
          : calendarManager.AttendeeStatus.TENTATIVE;
      const applyResponse = (target: calendarManager.Event): void => {
        const attendees = target.attendee ?? [];
        if (attendees.length === 0) throw new Error('You are not an attendee of this event');
        attendees[0].status = status;
        target.attendee = attendees;
      };
      applyResponse(event);
      let resultEventId = eventId;
      try {
        if (repeating && scope === 'this' && occurrence !== undefined) {
          const rule = event.recurrenceRule as calendarManager.RecurrenceRule;
          const excluded = rule.excludedDates !== undefined ? rule.excludedDates.slice() : [];
          if (!excluded.includes(occurrence)) excluded.push(occurrence);
          const updatedRule = cloneRule(rule) ?? { recurrenceFrequency: calendarManager.RecurrenceFrequency.DAILY };
          updatedRule.excludedDates = excluded;
          event.recurrenceRule = updatedRule;
          const single = cloneEvent(event);
          single.recurrenceRule = undefined;
          const duration = event.endTime - event.startTime;
          single.startTime = occurrence;
          single.endTime = occurrence + duration;
          await found.calendar.updateEvent(event);
          resultEventId = await found.calendar.addEvent(single);
        } else {
          await found.calendar.updateEvent(event);
        }
      } catch (error) {
        throw this.mapError(error as Object, 'write');
      }
      const result: Record<string, Object> = {};
      result['event_id'] = resultEventId;
      result['response'] = response;
      if (repeating && scope === 'this' && occurrence !== undefined) {
        result['occurrence_id'] = occurrence;
      }
      const json = JSON.stringify(result);
      appRuntime.rememberIdempotency(key, fingerprint, json);
      return textContent(json);
    });
  }

  private async findCalendar(id: number): Promise<calendarManager.Calendar | undefined> {
    const manager = calendarManager.getCalendarManager(appRuntime.requireContext());
    let calendars: Array<calendarManager.Calendar>;
    try {
      calendars = await manager.getAllCalendars();
    } catch (error) {
      throw this.mapError(error as Object, 'read');
    }
    for (let i = 0; i < calendars.length; i++) {
      if (calendars[i].id === id) return calendars[i];
    }
    return undefined;
  }

  private async findEvent(id: number): Promise<FoundEvent | undefined> {
    const manager = calendarManager.getCalendarManager(appRuntime.requireContext());
    let calendars: Array<calendarManager.Calendar>;
    try {
      calendars = await manager.getAllCalendars();
    } catch (error) {
      throw this.mapError(error as Object, 'read');
    }
    for (let i = 0; i < calendars.length; i++) {
      let events: Array<calendarManager.Event>;
      try {
        events = await calendars[i].getEvents();
      } catch (error) {
        continue;
      }
      for (let j = 0; j < events.length; j++) {
        if (events[j].id === id) {
          let event = events[j];
          try {
            const keys: Array<keyof calendarManager.Event> = [
              'id', 'type', 'title', 'description', 'location', 'startTime', 'endTime', 'isAllDay', 'timeZone',
              'recurrenceRule', 'attendee', 'reminderTime',
            ];
            const full = await calendars[i].getEvents(calendarManager.EventFilter.filterById([id]), keys);
            if (full.length > 0) {
              event = full[0];
            }
          } catch (error) {
            // Keep the event from the default projection.
          }
          const found: FoundEvent = { calendar: calendars[i], event };
          return found;
        }
      }
    }
    return undefined;
  }

  private metaFor(cal: calendarManager.Calendar): CalendarMeta {
    const existing = this.meta.get(cal.id);
    if (existing !== undefined) return existing;
    let displayName = cal.getAccount().displayName ?? cal.getAccount().name;
    if (displayName.length === 0) displayName = `Calendar ${cal.id}`;
    let color = '#039BE5';
    try {
      const config = cal.getConfig();
      if (typeof config.color === 'string' && config.color.length > 0) {
        color = config.color;
      }
    } catch (error) {
      color = '#039BE5';
    }
    const meta = new CalendarMeta(displayName, color, true);
    this.meta.set(cal.id, meta);
    return meta;
  }

  private isLocal(cal: calendarManager.Calendar): boolean {
    return cal.getAccount().type === calendarManager.CalendarType.LOCAL;
  }

  private validateIdempotencyKey(key: string): void {
    if (key.length < 1 || key.length > 200) {
      throw new Error('idempotency_key: must be between 1 and 200 characters');
    }
  }

  private checkIdempotency(key: string, fingerprint: string): string | undefined {
    const existing = appRuntime.idempotency.get(key);
    if (existing === undefined) return undefined;
    if (existing.fingerprint !== fingerprint) {
      throw new Error('idempotency_key was already used with different arguments');
    }
    return existing.resultJson;
  }

  private mapError(error: Object, operation: string): Error {
    const msg = messageOf(error);
    if (msg.toLowerCase().includes('permission') || msg.includes('201')) {
      return new Error('Calendar permission is not granted');
    }
    if (operation === 'read') {
      return new Error('The calendar could not be read');
    }
    return new Error('The calendar provider refused the change');
  }

  private addTool(handlers: Array<ToolHandler>, name: string, description: string, schema: JsonSchema, handler: (args: Record<string, Object>) => Promise<CallToolResult>): void {
    handlers.push(new ToolHandler(
      new ToolDefinition(name, description, toToolSchema(schema)),
      async (args: Record<string, Object>): Promise<CallToolResult> => {
        try {
          return await handler(args);
        } catch (error) {
          return errorResult(messageOf(error as Object));
        }
      },
    ));
  }
}
