const PRODUCT_NAME = 'Uriel';

/** Public labels only. Never use this to rewrite tool arguments, paths, or stored identifiers. */
export function formatProductLabel(label: string): string {
  return label.replace(
    /(^|[^a-zA-Z0-9])(aionui|aioncore|aionrs|aionhub|aionpro|aion)(?=$|[^a-zA-Z0-9])/gi,
    (_match, prefix: string, name: string) => {
      const suffixes: Record<string, string> = { aioncore: ' Core', aionrs: ' CLI', aionhub: ' Hub', aionpro: ' Pro' };
      const suffix = suffixes[name.toLowerCase()] ?? '';
      return `${prefix}${PRODUCT_NAME}${suffix}`;
    }
  );
}
