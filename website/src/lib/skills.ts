import data from '@/generated/skills.json';

export interface SkillInstall {
  label: string;
  cmd: string;
}

export interface SkillItem {
  slug: string;
  name: string;
  heading: string;
  group: string;
  groupTitle: string;
  tone: 'models' | 'containers' | 'runners';
  requiresNoodle: boolean;
  sourceRepo: string;
  sourcePath: string;
  githubUrl: string;
  description: string;
  seoTitle: string;
  seoDescription: string;
  summary: string[];
  sections: string[];
  install: SkillInstall[];
}

export interface SkillGroup {
  id: string;
  title: string;
  description: string;
  tone: 'models' | 'containers' | 'runners';
  slugs: string[];
}

export const skillsUpdated = data.updated;
export const allSkills = data.skills as SkillItem[];
export const skillGroups = data.groups as SkillGroup[];

export function getSkill(slug: string): SkillItem | undefined {
  return allSkills.find((s) => s.slug === slug);
}

export function skillsInGroup(groupId: string): SkillItem[] {
  return allSkills.filter((s) => s.group === groupId);
}
