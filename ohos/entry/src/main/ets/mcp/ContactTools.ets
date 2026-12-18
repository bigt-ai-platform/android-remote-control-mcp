import { contact } from '@kit.ContactsKit';
import { util } from '@kit.ArkTS';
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

class GroupRecord {
  groupId: number;
  title: string;
  accountId: string;
  system: boolean;

  constructor(groupId: number, title: string, accountId: string, system: boolean) {
    this.groupId = groupId;
    this.title = title;
    this.accountId = accountId;
    this.system = system;
  }
}

function asString(value: Object | undefined, fallback: string = ''): string {
  return typeof value === 'string' ? value as string : fallback;
}

function asBool(value: Object | undefined): boolean {
  return value === true;
}

function contactDisplayName(c: contact.Contact): string {
  if (c.name !== undefined) {
    if (c.name.fullName !== undefined && c.name.fullName.length > 0) {
      return c.name.fullName;
    }
    const parts: Array<string> = [];
    if (c.name.givenName !== undefined && c.name.givenName.length > 0) parts.push(c.name.givenName);
    if (c.name.middleName !== undefined && c.name.middleName.length > 0) parts.push(c.name.middleName);
    if (c.name.familyName !== undefined && c.name.familyName.length > 0) parts.push(c.name.familyName);
    if (parts.length > 0) return parts.join(' ');
  }
  if (c.phoneNumbers !== undefined && c.phoneNumbers.length > 0 && c.phoneNumbers[0].phoneNumber !== undefined) {
    return c.phoneNumbers[0].phoneNumber as string;
  }
  if (c.emails !== undefined && c.emails.length > 0 && c.emails[0].email !== undefined) {
    return c.emails[0].email as string;
  }
  return `Contact ${c.id ?? 0}`;
}

function contactId(c: contact.Contact): number {
  return c.id !== undefined ? c.id : 0;
}

function phoneType(p: contact.PhoneNumber): string {
  if (p.labelName !== undefined && p.labelName.length > 0) return p.labelName.toLowerCase();
  if (p.labelId === 2) return 'work';
  if (p.labelId === 1) return 'home';
  return 'mobile';
}

function emailType(e: contact.Email): string {
  if (e.labelName !== undefined && e.labelName.length > 0) return e.labelName.toLowerCase();
  if (e.labelId === 2) return 'work';
  return 'home';
}

function addressType(a: contact.PostalAddress): string {
  if (a.labelName !== undefined && a.labelName.length > 0) return a.labelName.toLowerCase();
  if (a.labelId === 2) return 'work';
  return 'home';
}

function formatPostalAddress(a: contact.PostalAddress): string {
  const parts: Array<string> = [];
  if (a.street !== undefined && a.street.length > 0) parts.push(a.street);
  if (a.city !== undefined && a.city.length > 0) parts.push(a.city);
  if (a.region !== undefined && a.region.length > 0) parts.push(a.region);
  if (a.postcode !== undefined && a.postcode.length > 0) parts.push(a.postcode);
  if (a.country !== undefined && a.country.length > 0) parts.push(a.country);
  if (a.postalAddress !== undefined && a.postalAddress.length > 0 && parts.length === 0) parts.push(a.postalAddress);
  return parts.join(', ');
}

function buildContactRecord(c: contact.Contact, starred: boolean = false): Record<string, Object> {
  const record: Record<string, Object> = {};
  record['contact_id'] = contactId(c);
  record['display_name'] = contactDisplayName(c);
  record['starred'] = starred;
  const phones: Array<Object> = [];
  const phoneList = c.phoneNumbers ?? [];
  for (let i = 0; i < phoneList.length; i++) {
    const phone = phoneList[i];
    const item: Record<string, Object> = {};
    item['normalized'] = phone.phoneNumber ?? '';
    item['number'] = phone.phoneNumber ?? '';
    item['type'] = phoneType(phone);
    phones.push(item as Object);
  }
  const emails: Array<Object> = [];
  const emailList = c.emails ?? [];
  for (let i = 0; i < emailList.length; i++) {
    const email = emailList[i];
    const item: Record<string, Object> = {};
    item['address'] = email.email ?? '';
    item['type'] = emailType(email);
    emails.push(item as Object);
  }
  record['phones'] = phones;
  record['emails'] = emails;
  return record;
}

function entrySectionLength(c: contact.Contact, section: string): number {
  if (section === 'phones') return (c.phoneNumbers ?? []).length;
  if (section === 'emails') return (c.emails ?? []).length;
  if (section === 'addresses') return (c.postalAddresses ?? []).length;
  if (section === 'organizations') return c.organization !== undefined ? 1 : 0;
  if (section === 'nicknames') return c.nickName !== undefined ? 1 : 0;
  if (section === 'events') return (c.events ?? []).length;
  if (section === 'websites') return (c.websites ?? []).length;
  if (section === 'ims') return (c.imAddresses ?? []).length;
  if (section === 'relations') return (c.relations ?? []).length;
  return 0;
}

const ENTRY_SECTIONS: Array<string> = [
  'phones', 'emails', 'addresses', 'organizations', 'nicknames', 'events', 'websites', 'ims', 'relations',
];

function entryIdFor(c: contact.Contact, section: string, index: number): number {
  let offset = 0;
  for (let i = 0; i < ENTRY_SECTIONS.length; i++) {
    if (ENTRY_SECTIONS[i] === section) {
      return offset + index + 1;
    }
    offset += entrySectionLength(c, ENTRY_SECTIONS[i]);
  }
  return -1;
}

interface RemovedEntry {
  section: string;
  index: number;
}

function removeEntryById(c: contact.Contact, entryId: number): RemovedEntry | undefined {
  let offset = 0;
  for (let i = 0; i < ENTRY_SECTIONS.length; i++) {
    const section = ENTRY_SECTIONS[i];
    const length = entrySectionLength(c, section);
    if (entryId > offset && entryId <= offset + length) {
      const index = entryId - offset - 1;
      if (section === 'phones') {
        const list = c.phoneNumbers ?? [];
        list.splice(index, 1);
        c.phoneNumbers = list;
      } else if (section === 'emails') {
        const list = c.emails ?? [];
        list.splice(index, 1);
        c.emails = list;
      } else if (section === 'addresses') {
        const list = c.postalAddresses ?? [];
        list.splice(index, 1);
        c.postalAddresses = list;
      } else if (section === 'organizations') {
        c.organization = undefined;
      } else if (section === 'nicknames') {
        c.nickName = undefined;
      } else if (section === 'events') {
        const list = c.events ?? [];
        list.splice(index, 1);
        c.events = list;
      } else if (section === 'websites') {
        const list = c.websites ?? [];
        list.splice(index, 1);
        c.websites = list;
      } else if (section === 'ims') {
        const list = c.imAddresses ?? [];
        list.splice(index, 1);
        c.imAddresses = list;
      } else if (section === 'relations') {
        const list = c.relations ?? [];
        list.splice(index, 1);
        c.relations = list;
      }
      const removed: RemovedEntry = { section, index };
      return removed;
    }
    offset += length;
  }
  return undefined;
}

class AddedEntryRef {
  section: string;
  index: number;

  constructor(section: string, index: number) {
    this.section = section;
    this.index = index;
  }
}

function buildContactDetail(c: contact.Contact, starred: boolean = false): Record<string, Object> {
  const record = buildContactRecord(c, starred);
  const parts: Array<Object> = [];
  const part: Record<string, Object> = {};
  part['raw_contact_id'] = contactId(c);
  part['account_id'] = 'local';
  part['writable'] = true;
  if (c.name !== undefined) {
    const name: Record<string, Object> = {};
    name['display'] = contactDisplayName(c);
    if (c.name.givenName !== undefined) name['given'] = c.name.givenName;
    if (c.name.middleName !== undefined) name['middle'] = c.name.middleName;
    if (c.name.familyName !== undefined) name['family'] = c.name.familyName;
    if (c.name.namePrefix !== undefined) name['prefix'] = c.name.namePrefix;
    if (c.name.nameSuffix !== undefined) name['suffix'] = c.name.nameSuffix;
    part['name'] = name as Object;
  }
  if (c.note !== undefined && c.note.noteContent !== undefined && c.note.noteContent.length > 0) {
    const note: Record<string, Object> = {};
    note['text'] = c.note.noteContent;
    part['note'] = note as Object;
  }
  const phones: Array<Object> = [];
  const phoneList = c.phoneNumbers ?? [];
  for (let i = 0; i < phoneList.length; i++) {
    const p = phoneList[i];
    const item: Record<string, Object> = {};
    item['entry_id'] = entryIdFor(c, 'phones', i);
    item['number'] = p.phoneNumber ?? '';
    item['normalized'] = p.phoneNumber ?? '';
    item['type'] = phoneType(p);
    if (p.labelName !== undefined) item['label'] = p.labelName;
    phones.push(item as Object);
  }
  if (phones.length > 0) part['phones'] = phones;
  const emails: Array<Object> = [];
  const emailList = c.emails ?? [];
  for (let i = 0; i < emailList.length; i++) {
    const e = emailList[i];
    const item: Record<string, Object> = {};
    item['entry_id'] = entryIdFor(c, 'emails', i);
    item['address'] = e.email ?? '';
    item['type'] = emailType(e);
    emails.push(item as Object);
  }
  if (emails.length > 0) part['emails'] = emails;
  const addresses: Array<Object> = [];
  const addressList = c.postalAddresses ?? [];
  for (let i = 0; i < addressList.length; i++) {
    const a = addressList[i];
    const item: Record<string, Object> = {};
    item['entry_id'] = entryIdFor(c, 'addresses', i);
    item['type'] = addressType(a);
    item['formatted'] = formatPostalAddress(a);
    if (a.street !== undefined) item['street'] = a.street;
    if (a.pobox !== undefined) item['pobox'] = a.pobox;
    if (a.neighborhood !== undefined) item['neighborhood'] = a.neighborhood;
    if (a.city !== undefined) item['city'] = a.city;
    if (a.region !== undefined) item['region'] = a.region;
    if (a.postcode !== undefined) item['postcode'] = a.postcode;
    if (a.country !== undefined) item['country'] = a.country;
    addresses.push(item as Object);
  }
  if (addresses.length > 0) part['addresses'] = addresses;
  if (c.organization !== undefined) {
    const orgs: Array<Object> = [];
    const org: Record<string, Object> = {};
    org['entry_id'] = entryIdFor(c, 'organizations', 0);
    if (c.organization.name !== undefined) org['company'] = c.organization.name;
    if (c.organization.title !== undefined) org['title'] = c.organization.title;
    orgs.push(org as Object);
    part['organizations'] = orgs;
  }
  if (c.nickName !== undefined && c.nickName.nickName !== undefined && c.nickName.nickName.length > 0) {
    const nicks: Array<Object> = [];
    const nick: Record<string, Object> = {};
    nick['entry_id'] = entryIdFor(c, 'nicknames', 0);
    nick['name'] = c.nickName.nickName;
    nicks.push(nick as Object);
    part['nicknames'] = nicks;
  }
  if (c.events !== undefined && c.events.length > 0) {
    const events: Array<Object> = [];
    for (let i = 0; i < c.events.length; i++) {
      const ev = c.events[i];
      const item: Record<string, Object> = {};
      item['entry_id'] = entryIdFor(c, 'events', i);
      item['date'] = ev.eventDate ?? '';
      item['type'] = ev.labelName !== undefined && ev.labelName.length > 0 ? ev.labelName : 'other';
      events.push(item as Object);
    }
    part['events'] = events;
  }
  if (c.websites !== undefined && c.websites.length > 0) {
    const sites: Array<Object> = [];
    for (let i = 0; i < c.websites.length; i++) {
      const item: Record<string, Object> = {};
      item['entry_id'] = entryIdFor(c, 'websites', i);
      item['url'] = c.websites[i].website ?? '';
      item['type'] = 'other';
      sites.push(item as Object);
    }
    part['websites'] = sites;
  }
  if (c.imAddresses !== undefined && c.imAddresses.length > 0) {
    const ims: Array<Object> = [];
    for (let i = 0; i < c.imAddresses.length; i++) {
      const item: Record<string, Object> = {};
      item['entry_id'] = entryIdFor(c, 'ims', i);
      item['handle'] = c.imAddresses[i].imAddress ?? '';
      item['protocol'] = c.imAddresses[i].labelName ?? '';
      ims.push(item as Object);
    }
    part['ims'] = ims;
  }
  if (c.relations !== undefined && c.relations.length > 0) {
    const relations: Array<Object> = [];
    for (let i = 0; i < c.relations.length; i++) {
      const item: Record<string, Object> = {};
      item['entry_id'] = entryIdFor(c, 'relations', i);
      item['name'] = c.relations[i].relationName ?? '';
      item['type'] = c.relations[i].labelName ?? 'other';
      relations.push(item as Object);
    }
    part['relations'] = relations;
  }
  parts.push(part as Object);
  record['parts'] = parts;
  return record;
}

function buildNameFromArgs(name: Record<string, Object>): contact.Name {
  const result = new contact.Name();
  const given = asString(name['given']);
  const middle = asString(name['middle']);
  const family = asString(name['family']);
  const prefix = asString(name['prefix']);
  const suffix = asString(name['suffix']);
  if (given.length === 0 && middle.length === 0 && family.length === 0 && prefix.length === 0 && suffix.length === 0) {
    throw new Error('name: at least one name field is required');
  }
  if (given.length > 0) result.givenName = given;
  if (middle.length > 0) result.middleName = middle;
  if (family.length > 0) result.familyName = family;
  if (prefix.length > 0) result.namePrefix = prefix;
  if (suffix.length > 0) result.nameSuffix = suffix;
  result.fullName = `${prefix} ${given} ${middle} ${family} ${suffix}`.replace(/\s+/g, ' ').trim();
  result.hasName = true;
  return result;
}

export class ContactTools {
  private readonly groups: Map<number, GroupRecord> = new Map();
  private readonly memberships: Map<number, Set<number>> = new Map();
  private nextGroupId: number = 900000;
  private cache: Map<number, contact.Contact> = new Map();
  private readonly starredContacts: Set<number> = new Set<number>();
  private groupsLoaded: boolean = false;

  register(handlers: Array<ToolHandler>): void {
    this.addTool(handlers, 'list_contact_accounts', 'Lists the contacts accounts.', schemaObject(), async () => {
      const accounts: Array<Object> = [];
      const account: Record<string, Object> = {};
      account['account_id'] = 'local';
      account['account_type'] = 'LOCAL';
      account['account_name'] = 'Local';
      account['local'] = true;
      account['writable'] = true;
      accounts.push(account as Object);
      return untrustedTextResult(JSON.stringify(accounts));
    });

    const searchSchema = schemaObject();
    addProp(searchSchema, 'query', str('Text to find.'), false);
    addProp(searchSchema, 'limit', integer('Contacts per page.', 1, 200), false);
    addProp(searchSchema, 'offset', integer('Contacts to skip.', 0), false);
    this.addTool(handlers, 'search_contacts', 'Finds contacts matching a query.', searchSchema, async (args) => {
      const reader = new ArgReader(args);
      const query = reader.optionalString('query', '').trim().toLowerCase();
      const limit = reader.optionalInt('limit', 50);
      const offset = reader.optionalInt('offset', 0);
      if (limit < 1 || limit > 200) throw new Error('limit: must be between 1 and 200');
      if (offset < 0) throw new Error('offset: must be 0 or more');
      const contacts = await this.loadContacts();
      const matches: Array<Record<string, Object>> = [];
      for (let i = 0; i < contacts.length; i++) {
        const c = contacts[i];
        if (query.length > 0 && !this.matchesQuery(c, query)) {
          continue;
        }
        matches.push(buildContactRecord(c, this.starredContacts.has(contactId(c))));
      }
      matches.sort((a: Record<string, Object>, b: Record<string, Object>) => {
        return asString(a['display_name']).localeCompare(asString(b['display_name']));
      });
      const total = matches.length;
      const start = Math.min(offset, total);
      const end = Math.min(start + limit, total);
      const page: Array<Object> = [];
      for (let i = start; i < end; i++) {
        page.push(matches[i] as Object);
      }
      const result: Record<string, Object> = {};
      result['contacts'] = page;
      result['total'] = total;
      result['offset'] = offset;
      result['has_more'] = end < total;
      return untrustedTextResult(JSON.stringify(result));
    });

    const getSchema = schemaObject();
    addProp(getSchema, 'contact_id', integer('Contact id.'), true);
    addProp(getSchema, 'include_photo', bool('Also returns the photo.'), false);
    this.addTool(handlers, 'get_contact', 'Returns a contact with its parts and entries.', getSchema, async (args) => {
      const reader = new ArgReader(args);
      const id = reader.requireInt('contact_id');
      const includePhoto = reader.optionalBool('include_photo', false);
      const c = await this.findContact(id);
      if (c === undefined) {
        throw new Error('contact_id not found');
      }
      const record = buildContactDetail(c, this.starredContacts.has(id));
      if (!includePhoto) {
        return untrustedTextResult(JSON.stringify(record));
      }
      const photoValue: Object = nullValue();
      record['photo'] = photoValue;
      return untrustedTextResult(JSON.stringify(record));
    });

    const createSchema = schemaObject();
    addProp(createSchema, 'account_id', str('Writable account id.'), true);
    addProp(createSchema, 'idempotency_key', str('Idempotency key.'), true);
    addProp(createSchema, 'name', freeObject('Name fields.'), false);
    addProp(createSchema, 'note', freeObject('Note object.'), false);
    for (const key of ['nicknames', 'phones', 'emails', 'addresses', 'organizations', 'events', 'websites', 'ims', 'relations']) {
      addProp(createSchema, key, arr(freeObject(), key), false);
    }
    addProp(createSchema, 'starred', bool('Stars the contact.'), false);
    addProp(createSchema, 'group_ids', arr(integer(), 'Groups to add the contact to.'), false);
    this.addTool(handlers, 'create_contact', 'Creates a contact in a writable account.', createSchema, async (args) => {
      const reader = new ArgReader(args);
      reader.requireString('account_id');
      const key = reader.requireString('idempotency_key');
      this.validateIdempotencyKey(key);
      const fingerprint = JSON.stringify(args);
      const cached = this.checkIdempotency(key, fingerprint);
      if (cached !== undefined) {
        return textContent(cached);
      }
      const nameArg = reader.optionalObject('name');
      const phoneArgs = reader.optionalArray('phones');
      const emailArgs = reader.optionalArray('emails');
      if (nameArg === undefined && (phoneArgs === undefined || phoneArgs.length === 0) && (emailArgs === undefined || emailArgs.length === 0)) {
        throw new Error('at least a name, phone number or email address is required');
      }
      const c = new contact.Contact();
      if (nameArg !== undefined) c.name = buildNameFromArgs(nameArg);
      if (phoneArgs !== undefined) {
        const phones: Array<contact.PhoneNumber> = [];
        for (let i = 0; i < phoneArgs.length; i++) {
          const item = phoneArgs[i] as Record<string, Object>;
          const number = asString(item['number']);
          if (number.length === 0) throw new Error(`phones[${i}].number: required`);
          const p = new contact.PhoneNumber();
          p.phoneNumber = number;
          const label = asString(item['type'], 'mobile');
          p.labelName = label;
          phones.push(p);
        }
        c.phoneNumbers = phones;
      }
      if (emailArgs !== undefined) {
        const emails: Array<contact.Email> = [];
        for (let i = 0; i < emailArgs.length; i++) {
          const item = emailArgs[i] as Record<string, Object>;
          const address = asString(item['address']);
          if (address.length === 0) throw new Error(`emails[${i}].address: required`);
          const e = new contact.Email();
          e.email = address;
          e.labelName = asString(item['type'], 'home');
          emails.push(e);
        }
        c.emails = emails;
      }
      const noteArg = reader.optionalObject('note');
      if (noteArg !== undefined) {
        const note = new contact.Note();
        note.noteContent = asString(noteArg['text']);
        c.note = note;
      }
      const orgArgs = reader.optionalArray('organizations');
      if (orgArgs !== undefined && orgArgs.length > 0) {
        const item = orgArgs[0] as Record<string, Object>;
        const org = new contact.Organization();
        org.name = asString(item['company']);
        org.title = asString(item['title']);
        c.organization = org;
      }
      const nickArgs = reader.optionalArray('nicknames');
      if (nickArgs !== undefined && nickArgs.length > 0) {
        const nick = new contact.NickName();
        nick.nickName = asString((nickArgs[0] as Record<string, Object>)['name']);
        c.nickName = nick;
      }
      const addressArgs = reader.optionalArray('addresses');
      if (addressArgs !== undefined && addressArgs.length > 0) {
        const addresses: Array<contact.PostalAddress> = [];
        for (let i = 0; i < addressArgs.length; i++) {
          const item = addressArgs[i] as Record<string, Object>;
          const a = new contact.PostalAddress();
          a.street = asString(item['street']);
          a.city = asString(item['city']);
          a.region = asString(item['region']);
          a.postcode = asString(item['postcode']);
          a.country = asString(item['country']);
          a.labelName = asString(item['type'], 'home');
          addresses.push(a);
        }
        c.postalAddresses = addresses;
      }
      const eventArgs = reader.optionalArray('events');
      if (eventArgs !== undefined && eventArgs.length > 0) {
        const events: Array<contact.Event> = [];
        for (let i = 0; i < eventArgs.length; i++) {
          const item = eventArgs[i] as Record<string, Object>;
          const ev = new contact.Event();
          ev.eventDate = asString(item['date']);
          ev.labelName = asString(item['type'], 'other');
          events.push(ev);
        }
        c.events = events;
      }
      const websiteArgs = reader.optionalArray('websites');
      if (websiteArgs !== undefined && websiteArgs.length > 0) {
        const websites: Array<contact.Website> = [];
        for (let i = 0; i < websiteArgs.length; i++) {
          const item = websiteArgs[i] as Record<string, Object>;
          const w = new contact.Website();
          w.website = asString(item['url']);
          websites.push(w);
        }
        c.websites = websites;
      }
      const imArgs = reader.optionalArray('ims');
      if (imArgs !== undefined && imArgs.length > 0) {
        const ims: Array<contact.ImAddress> = [];
        for (let i = 0; i < imArgs.length; i++) {
          const item = imArgs[i] as Record<string, Object>;
          const im = new contact.ImAddress();
          im.imAddress = asString(item['handle']);
          im.labelName = asString(item['protocol'], '');
          ims.push(im);
        }
        c.imAddresses = ims;
      }
      const relationArgs = reader.optionalArray('relations');
      if (relationArgs !== undefined && relationArgs.length > 0) {
        const relations: Array<contact.Relation> = [];
        for (let i = 0; i < relationArgs.length; i++) {
          const item = relationArgs[i] as Record<string, Object>;
          const rel = new contact.Relation();
          rel.relationName = asString(item['name']);
          rel.labelName = asString(item['type'], 'other');
          relations.push(rel);
        }
        c.relations = relations;
      }
      if (args['starred'] === true) {
        // Applied after the contact receives its id.
      }
      let id: number;
      try {
        id = await contact.addContact(appRuntime.requireContext(), c);
      } catch (error) {
        throw this.mapContactError(error as Object, 'add');
      }
      if (args['starred'] === true) {
        this.starredContacts.add(id);
      }
      const groupIds = reader.has('group_ids') ? reader.requireIntArray('group_ids') : [];
      if (groupIds.length > 0) {
        const set = new Set<number>();
        for (let i = 0; i < groupIds.length; i++) set.add(groupIds[i]);
        this.memberships.set(id, set);
      }
      const result: Record<string, Object> = {};
      result['contact_id'] = id;
      result['raw_contact_id'] = id;
      const resultJson = JSON.stringify(result);
      appRuntime.rememberIdempotency(key, fingerprint, resultJson);
      return textContent(resultJson);
    });

    const updateSchema = schemaObject();
    addProp(updateSchema, 'contact_id', integer('Contact id.'), true);
    addProp(updateSchema, 'idempotency_key', str('Idempotency key.'), true);
    addProp(updateSchema, 'operations', arr(freeObject(), 'Operations.', 1), true);
    addProp(updateSchema, 'account_id', str('Account of the part to write to.'), false);
    this.addTool(handlers, 'update_contact', 'Changes a contact with a list of operations.', updateSchema, async (args) => {
      const reader = new ArgReader(args);
      const contactIdValue = reader.requireInt('contact_id');
      const key = reader.requireString('idempotency_key');
      this.validateIdempotencyKey(key);
      const ops = reader.requireArray('operations');
      if (ops.length === 0) throw new Error('operations: must not be empty');
      const fingerprint = JSON.stringify(args);
      const cached = this.checkIdempotency(key, fingerprint);
      if (cached !== undefined) {
        return textContent(cached);
      }
      const c = await this.findContact(contactIdValue);
      if (c === undefined) throw new Error('contact_id not found');
      const addedEntries: Array<AddedEntryRef> = [];
      for (let i = 0; i < ops.length; i++) {
        const op = ops[i] as Record<string, Object>;
        const kind = asString(op['op']);
        if (kind === 'add_phone') {
          const phones = c.phoneNumbers ?? [];
          const p = new contact.PhoneNumber();
          p.phoneNumber = asString(op['number']);
          p.labelName = asString(op['type'], 'mobile');
          phones.push(p);
          c.phoneNumbers = phones;
          addedEntries.push(new AddedEntryRef('phones', phones.length - 1));
        } else if (kind === 'add_email') {
          const emails = c.emails ?? [];
          const e = new contact.Email();
          e.email = asString(op['address']);
          e.labelName = asString(op['type'], 'home');
          emails.push(e);
          c.emails = emails;
          addedEntries.push(new AddedEntryRef('emails', emails.length - 1));
        } else if (kind === 'set_name') {
          c.name = buildNameFromArgs(op);
        } else if (kind === 'set_note') {
          const note = new contact.Note();
          note.noteContent = asString(op['text']);
          c.note = note;
        } else if (kind === 'add_to_group') {
          const groupId = op['group_id'];
          if (typeof groupId === 'number') {
            let set = this.memberships.get(contactIdValue);
            if (set === undefined) {
              set = new Set<number>();
              this.memberships.set(contactIdValue, set);
            }
            set.add(groupId as number);
          }
        } else if (kind === 'remove_from_group') {
          const groupId = op['group_id'];
          if (typeof groupId === 'number') {
            const set = this.memberships.get(contactIdValue);
            if (set !== undefined) set.delete(groupId as number);
          }
        } else if (kind === 'add_address') {
          const addresses = c.postalAddresses ?? [];
          const a = new contact.PostalAddress();
          a.street = asString(op['street']);
          a.city = asString(op['city']);
          a.region = asString(op['region']);
          a.postcode = asString(op['postcode']);
          a.country = asString(op['country']);
          a.labelName = asString(op['type'], 'home');
          addresses.push(a);
          c.postalAddresses = addresses;
          addedEntries.push(new AddedEntryRef('addresses', addresses.length - 1));
        } else if (kind === 'add_nickname') {
          const nick = new contact.NickName();
          nick.nickName = asString(op['name']);
          c.nickName = nick;
          addedEntries.push(new AddedEntryRef('nicknames', 0));
        } else if (kind === 'add_organization') {
          const org = new contact.Organization();
          org.name = asString(op['company']);
          org.title = asString(op['title']);
          c.organization = org;
          addedEntries.push(new AddedEntryRef('organizations', 0));
        } else if (kind === 'add_event') {
          const events = c.events ?? [];
          const ev = new contact.Event();
          ev.eventDate = asString(op['date']);
          ev.labelName = asString(op['type'], 'other');
          events.push(ev);
          c.events = events;
          addedEntries.push(new AddedEntryRef('events', events.length - 1));
        } else if (kind === 'add_website') {
          const sites = c.websites ?? [];
          const w = new contact.Website();
          w.website = asString(op['url']);
          sites.push(w);
          c.websites = sites;
          addedEntries.push(new AddedEntryRef('websites', sites.length - 1));
        } else if (kind === 'add_im') {
          const ims = c.imAddresses ?? [];
          const im = new contact.ImAddress();
          im.imAddress = asString(op['handle']);
          im.labelName = asString(op['protocol'], '');
          ims.push(im);
          c.imAddresses = ims;
          addedEntries.push(new AddedEntryRef('ims', ims.length - 1));
        } else if (kind === 'add_relation') {
          const relations = c.relations ?? [];
          const rel = new contact.Relation();
          rel.relationName = asString(op['name']);
          rel.labelName = asString(op['type'], 'other');
          relations.push(rel);
          c.relations = relations;
          addedEntries.push(new AddedEntryRef('relations', relations.length - 1));
        } else if (kind === 'set_starred') {
          if (op['starred'] === true) {
            this.starredContacts.add(contactIdValue);
          } else {
            this.starredContacts.delete(contactIdValue);
          }
        } else if (kind === 'remove_entry') {
          const entryIdValue = op['entry_id'];
          if (typeof entryIdValue !== 'number' || !Number.isInteger(entryIdValue)) {
            throw new Error(`operations[${i}].entry_id: expected an integer id`);
          }
          const removed = removeEntryById(c, entryIdValue as number);
          if (removed === undefined) {
            throw new Error(`operations[${i}].entry_id: entry not found`);
          }
          for (let a = addedEntries.length - 1; a >= 0; a--) {
            const ref = addedEntries[a];
            if (ref.section !== removed.section) continue;
            if (ref.index === removed.index) {
              addedEntries.splice(a, 1);
            } else if (ref.index > removed.index) {
              ref.index -= 1;
            }
          }
        } else {
          throw new Error(`operations[${i}]: unknown operation`);
        }
      }
      try {
        await contact.updateContact(appRuntime.requireContext(), c);
      } catch (error) {
        throw this.mapContactError(error as Object, 'update');
      }
      const result: Record<string, Object> = {};
      result['contact_id'] = contactIdValue;
      result['raw_contact_id'] = contactIdValue;
      const ids: Array<Object> = [];
      for (let i = 0; i < addedEntries.length; i++) {
        ids.push(entryIdFor(c, addedEntries[i].section, addedEntries[i].index));
      }
      result['added_entry_ids'] = ids;
      const resultJson = JSON.stringify(result);
      appRuntime.rememberIdempotency(key, fingerprint, resultJson);
      return textContent(resultJson);
    });

    const deleteSchema = schemaObject();
    addProp(deleteSchema, 'contact_id', integer('Contact id.'), true);
    addProp(deleteSchema, 'confirm', bool('Must be true.'), true);
    this.addTool(handlers, 'delete_contact', 'Deletes a whole contact.', deleteSchema, async (args) => {
      const reader = new ArgReader(args);
      const id = reader.requireInt('contact_id');
      const confirm = args['confirm'];
      if (confirm !== true) {
        throw new Error('confirm: must be true, set ONLY after the user explicitly asked for this');
      }
      const c = await this.findContact(id);
      if (c === undefined) throw new Error('contact_id not found');
      if (c.key === undefined) throw new Error('Action failed: contact key is unavailable');
      try {
        await contact.deleteContact(appRuntime.requireContext(), c.key);
      } catch (error) {
        throw this.mapContactError(error as Object, 'delete');
      }
      const result: Record<string, Object> = {};
      result['deleted_contact_id'] = id;
      return textContent(JSON.stringify(result));
    });

    const listGroupsSchema = schemaObject();
    addProp(listGroupsSchema, 'account_id', str('Account id.'), false);
    this.addTool(handlers, 'list_contact_groups', 'Lists contact groups.', listGroupsSchema, async (args) => {
      const reader = new ArgReader(args);
      const accountId = reader.optionalString('account_id', '');
      await this.loadGroups();
      const groups: Array<Object> = [];
      this.groups.forEach((group: GroupRecord) => {
        if (accountId.length > 0 && group.accountId !== accountId) return;
        const item: Record<string, Object> = {};
        item['group_id'] = group.groupId;
        item['account_id'] = group.accountId;
        item['title'] = group.title;
        item['system'] = group.system;
        let memberCount = 0;
        this.memberships.forEach((memberGroups: Set<number>) => {
          if (memberGroups.has(group.groupId)) memberCount += 1;
        });
        item['member_count'] = memberCount;
        groups.push(item as Object);
      });
      const result: Record<string, Object> = {};
      result['groups'] = groups;
      return untrustedTextResult(JSON.stringify(result));
    });

    const createGroupSchema = schemaObject();
    addProp(createGroupSchema, 'account_id', str('Writable account id.'), true);
    addProp(createGroupSchema, 'title', str('Group title.'), true);
    addProp(createGroupSchema, 'idempotency_key', str('Idempotency key.'), true);
    this.addTool(handlers, 'create_contact_group', 'Creates a group in a writable account.', createGroupSchema, async (args) => {
      const reader = new ArgReader(args);
      const accountId = reader.requireString('account_id');
      const title = reader.requireString('title').trim();
      if (title.length === 0) throw new Error('title: must not be blank');
      if (title.length > 500) throw new Error('The title is too long: shorten it');
      const key = reader.requireString('idempotency_key');
      this.validateIdempotencyKey(key);
      const fingerprint = JSON.stringify(args);
      const cached = this.checkIdempotency(key, fingerprint);
      if (cached !== undefined) return textContent(cached);
      await this.loadGroups();
      const groupId = this.nextGroupId++;
      this.groups.set(groupId, new GroupRecord(groupId, title, accountId, false));
      const result: Record<string, Object> = {};
      result['group_id'] = groupId;
      const json = JSON.stringify(result);
      appRuntime.rememberIdempotency(key, fingerprint, json);
      return textContent(json);
    });

    const renameSchema = schemaObject();
    addProp(renameSchema, 'group_id', integer('Group id.'), true);
    addProp(renameSchema, 'title', str('New group title.'), true);
    this.addTool(handlers, 'rename_contact_group', 'Renames a group.', renameSchema, async (args) => {
      const reader = new ArgReader(args);
      const groupId = reader.requireInt('group_id');
      const title = reader.requireString('title').trim();
      if (title.length === 0) throw new Error('title: must not be blank');
      if (title.length > 500) throw new Error('The title is too long: shorten it');
      await this.loadGroups();
      const group = this.groups.get(groupId);
      if (group === undefined) throw new Error('group_id not found');
      if (group.system) throw new Error('The group is a system group');
      group.title = title;
      const result: Record<string, Object> = {};
      result['group_id'] = groupId;
      return textContent(JSON.stringify(result));
    });

    const deleteGroupSchema = schemaObject();
    addProp(deleteGroupSchema, 'group_id', integer('Group id.'), true);
    addProp(deleteGroupSchema, 'confirm', bool('Must be true.'), true);
    this.addTool(handlers, 'delete_contact_group', 'Deletes a group.', deleteGroupSchema, async (args) => {
      const reader = new ArgReader(args);
      const groupId = reader.requireInt('group_id');
      if (args['confirm'] !== true) {
        throw new Error('confirm: must be true, set ONLY after the user explicitly asked for this');
      }
      await this.loadGroups();
      const group = this.groups.get(groupId);
      if (group === undefined) throw new Error('group_id not found');
      if (group.system) throw new Error('The group is a system group');
      this.groups.delete(groupId);
      this.memberships.forEach((memberGroups: Set<number>) => {
        memberGroups.delete(groupId);
      });
      const result: Record<string, Object> = {};
      result['deleted_group_id'] = groupId;
      return textContent(JSON.stringify(result));
    });
  }

  private async loadContacts(): Promise<Array<contact.Contact>> {
    try {
      const list = await contact.queryContacts(appRuntime.requireContext());
      this.cache = new Map();
      for (let i = 0; i < list.length; i++) {
        this.cache.set(contactId(list[i]), list[i]);
      }
      return list;
    } catch (error) {
      throw this.mapContactError(error as Object, 'read');
    }
  }

  private async findContact(id: number): Promise<contact.Contact | undefined> {
    const list = await this.loadContacts();
    for (let i = 0; i < list.length; i++) {
      if (contactId(list[i]) === id) return list[i];
    }
    return undefined;
  }

  private matchesQuery(c: contact.Contact, query: string): boolean {
    if (contactDisplayName(c).toLowerCase().includes(query)) return true;
    const phones = c.phoneNumbers ?? [];
    for (let i = 0; i < phones.length; i++) {
      if ((phones[i].phoneNumber ?? '').toLowerCase().includes(query)) return true;
    }
    const emails = c.emails ?? [];
    for (let i = 0; i < emails.length; i++) {
      if ((emails[i].email ?? '').toLowerCase().includes(query)) return true;
    }
    if (c.note !== undefined && (c.note.noteContent ?? '').toLowerCase().includes(query)) return true;
    if (c.organization !== undefined) {
      if ((c.organization.name ?? '').toLowerCase().includes(query)) return true;
      if ((c.organization.title ?? '').toLowerCase().includes(query)) return true;
    }
    return false;
  }

  private async loadGroups(): Promise<void> {
    if (this.groupsLoaded) return;
    this.groupsLoaded = true;
    try {
      const list = await contact.queryGroups(appRuntime.requireContext());
      for (let i = 0; i < list.length; i++) {
        const g = list[i];
        const id = g.groupId ?? this.nextGroupId++;
        const title = g.title ?? `Group ${id}`;
        this.groups.set(id, new GroupRecord(id, title, 'local', false));
      }
    } catch (error) {
      // Keep the in-memory group list usable when system groups are unavailable.
    }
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

  private mapContactError(error: Object, operation: string): Error {
    const msg = messageOf(error);
    if (msg.toLowerCase().includes('permission') || msg.includes('201')) {
      return new Error('Contacts permission is not granted');
    }
    if (operation === 'read') {
      return new Error('The contacts provider could not be read');
    }
    return new Error('The contacts provider refused the change');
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
