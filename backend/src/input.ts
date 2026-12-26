/** A request the caller has to change. Its message is safe to send back. */
export class InvalidInput extends Error {}

type Fields = Record<string, unknown>;

export function object(value: unknown, name: string): Fields {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) {
    throw new InvalidInput(`${name} must be an object`);
  }
  return value as Fields;
}

export function list<T>(value: unknown, name: string, read: (item: Fields, name: string) => T): T[] {
  if (value === undefined || value === null) return [];
  if (!Array.isArray(value)) throw new InvalidInput(`${name} must be a list`);
  return value.map((item, index) => read(object(item, `${name}[${index}]`), `${name}[${index}]`));
}

export function text(value: unknown, name: string): string {
  if (typeof value !== 'string') throw new InvalidInput(`${name} must be text`);
  return value.replaceAll('\u0000', '');
}

export function optionalText(value: unknown, name: string): string | null {
  return value === undefined || value === null ? null : text(value, name);
}

export function identifier(value: unknown, name: string): string {
  const id = text(value, name).trim();
  if (!id || id.length > 200) throw new InvalidInput(`${name} must have 1 to 200 characters`);
  return id;
}

export function whole(value: unknown, name: string): number {
  if (typeof value !== 'number' || !Number.isSafeInteger(value) || value < 0) {
    throw new InvalidInput(`${name} must be a whole number, zero or more`);
  }
  return value;
}

export function date(value: unknown, name: string): string {
  const parsed = new Date(text(value, name));
  if (Number.isNaN(parsed.getTime())) throw new InvalidInput(`${name} must be a date`);
  return parsed.toISOString();
}

export function optionalDate(value: unknown, name: string): string | null {
  return value === undefined || value === null ? null : date(value, name);
}
