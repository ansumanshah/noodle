import type { SimpleIcon } from 'simple-icons';

interface BrandIconProps {
  icon: SimpleIcon;
  size?: number;
  className?: string;
}

// A brand mark from Simple Icons (CC0 data), one colour via currentColor so it reads as "works with", not an endorsement.
export function BrandIcon({ icon, size = 18, className }: BrandIconProps) {
  return (
    <svg viewBox="0 0 24 24" width={size} height={size} fill="currentColor" aria-hidden="true" className={className}>
      <path d={icon.path} />
    </svg>
  );
}
