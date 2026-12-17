/**
 * Adapted from T3 Code (MIT, © 2026 T3 Tools Inc.), commit
 * `dc7270581800518b9d7d4db6c8e13852067c8c2d`: `apps/web/src/components/usage/UsageShareBar.tsx`.
 * Arco `Tooltip` replaces the t3code tooltip primitives and theme tokens become Arco variables.
 */
import { Tooltip } from '@arco-design/web-react';
import React from 'react';
import { formatPercent } from '../logic/usageFormat';

export type ShareSegment = {
  readonly label: string;
  readonly value: number;
  readonly color: string;
};

const UsageShareBar: React.FC<{
  label: string;
  segments: readonly ShareSegment[];
  format: (value: number) => string;
  aside?: React.ReactNode;
}> = ({ label, segments, format, aside }) => {
  const visible = segments.filter((segment) => segment.value > 0);
  const total = visible.reduce((sum, segment) => sum + segment.value, 0);
  if (total <= 0) return null;

  return (
    <div className='flex min-w-0 flex-col gap-10px'>
      <div className='flex items-baseline justify-between gap-12px'>
        <h3 className='m-0 text-14px font-medium text-t-primary'>{label}</h3>
        {aside ? <div className='text-12px text-t-secondary'>{aside}</div> : null}
      </div>
      <div className='flex h-8px w-full overflow-hidden rd-4px bg-fill-3' role='img' aria-label={label}>
        {visible.map((segment) => (
          <Tooltip key={segment.label} content={`${segment.label}: ${format(segment.value)}`}>
            <div style={{ width: `${(segment.value / total) * 100}%`, background: segment.color }} />
          </Tooltip>
        ))}
      </div>
      <ul className='m-0 flex list-none flex-wrap gap-x-16px gap-y-4px p-0 text-12px text-t-secondary'>
        {visible.map((segment) => (
          <li key={segment.label} className='flex items-center gap-6px'>
            <span className='inline-block size-8px rd-2px' style={{ background: segment.color }} />
            <span>{segment.label}</span>
            <span className='text-t-primary'>{format(segment.value)}</span>
            <span>{formatPercent(segment.value / total)}</span>
          </li>
        ))}
      </ul>
    </div>
  );
};

export default UsageShareBar;
