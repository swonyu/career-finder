// Only copy recognized values from employer-published fields on this posting.
const employmentLabels = new Map([
  ['fulltime', 'Full-time'], ['full time', 'Full-time'], ['دوام كامل', 'Full-time'],
  ['parttime', 'Part-time'], ['part time', 'Part-time'], ['دوام جزئي', 'Part-time'],
  ['contract', 'Contract'], ['عقد', 'Contract'], ['temporary', 'Temporary'], ['مؤقت', 'Temporary'],
  ['seasonal', 'Seasonal'], ['موسمي', 'Seasonal'],
  ['intern', 'Internship'], ['internship', 'Internship'], ['تدريب', 'Internship'],
  ['permanent', 'Permanent'], ['دائم', 'Permanent']
]);
export function employmentLabel(value) {
  if (typeof value !== 'string' || value.length > 60) return undefined;
  return employmentLabels.get(value.trim().toLowerCase().replace(/[-_‐‑]/g, ' '));
}
const experienceFields = new Map([
  ['required experience', 'required'], ['الخبرة المطلوبة', 'required'],
  ['minimum experience', 'minimum'], ['الحد الأدنى للخبرة', 'minimum'],
  ['preferred experience', 'preferred'], ['الخبرة المفضلة', 'preferred']
]);
export function publicGreenhouseTerms(metadata) {
  if (!Array.isArray(metadata) || metadata.length > 128) return {};
  const fields = metadata.map(field => ({name: typeof field?.name === 'string' ? field.name.trim().toLowerCase() : '', value: field?.value}));
  const employment = fields.filter(field => ['employment type', 'contract type', 'نوع التوظيف', 'نوع العقد'].includes(field.name));
  const experience = fields.filter(field => experienceFields.has(field.name));
  const terms = {};
  if (employment.length === 1) {
    const label = employmentLabel(employment[0].value);
    if (label) terms.publishedEmploymentType = label;
  }
  if (experience.length === 1 && typeof experience[0].value === 'string') {
    const value = experience[0].value.trim();
    // A qualification must fit in full. Free-form prose and mixed or ambiguous requirements stay in the posting.
    const numeric = value.replace(/[٠-٩۰-۹]/gu, digit => String(digit.charCodeAt(0) % 16));
    const duration = /^(\d{1,2})\s*(?:(?:[-–—]|to|إلى)\s*(\d{1,2})|(\+))?\s*(years?|months?|سنوات|سنة|أشهر|شهور|شهر)$/iu;
    const parsed = value.length <= 50 && !/[\x00-\x1f\x7f-\x9f\u2028\u2029]/u.test(value) ? duration.exec(numeric) : null;
    if (parsed && (parsed[2] === undefined || Number(parsed[1]) <= Number(parsed[2]))) {
      const [, quantity, upper, plus, unit] = parsed;
      terms.publishedExperience = {
        kind: experienceFields.get(experience[0].name), value, quantity: Number(quantity),
        unit: /^(?:years?|سنوات|سنة)$/iu.test(unit) ? 'year' : 'month',
        ...(upper === undefined ? {} : {upperQuantity: Number(upper)}),
        ...(plus ? {atLeast: true} : {})
      };
    }
  }
  return terms;
}
