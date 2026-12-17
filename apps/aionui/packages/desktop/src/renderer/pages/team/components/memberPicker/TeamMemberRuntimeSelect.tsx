import React, { useMemo } from 'react';
import { Button, Select, Tooltip } from '@arco-design/web-react';
import { Lightning } from '@icon-park/react';
import { useTranslation } from 'react-i18next';
import { useManagedAgentRuntimeCatalog } from '@/renderer/hooks/agent/useManagedAgents';
import { buildAgentRuntimeThoughtLevelOption } from '@/renderer/utils/model/agentRuntimeCatalog';
import { ULTRACODE_THOUGHT_LEVEL, confirmUltracodeCost } from '@/renderer/components/agent/runtimeSelectorOptions';

/** Backends whose CLI accepts a fast-output seed (see `fast_mode_args` in aioncore). */
const FAST_MODE_BACKENDS = new Set(['claude', 'codex']);

type Props = {
  agentId?: string;
  thoughtLevel?: string;
  fast?: boolean;
  onChange: (patch: { thoughtLevel?: string; fast?: boolean }) => void;
};

/**
 * Per-member effort (low … max, ultracode) and Standard/Fast speed for Team
 * creation. Options come from the member's managed agent catalog, the same
 * source the new-chat effort picker uses, so each provider shows its own levels.
 */
const TeamMemberRuntimeSelect: React.FC<Props> = ({ agentId, thoughtLevel, fast, onChange }) => {
  const { t } = useTranslation();
  const agents = useManagedAgentRuntimeCatalog();
  const agent = agents.find((entry) => entry.id === agentId);
  const effortOption = useMemo(() => buildAgentRuntimeThoughtLevelOption(agent), [agent]);
  const supportsFast = Boolean(agent?.backend && FAST_MODE_BACKENDS.has(agent.backend));

  if (!effortOption && !supportsFast) return null;

  const handleEffortChange = async (value: string | undefined) => {
    // A Team multiplies whatever each member spends, so ultracode always asks.
    if (value === ULTRACODE_THOUGHT_LEVEL && !(await confirmUltracodeCost(t))) return;
    onChange({ thoughtLevel: value });
  };

  return (
    <div className='flex items-center gap-4px' data-testid='team-member-runtime'>
      {effortOption && effortOption.options.length > 0 && (
        <Select
          className='min-w-110px'
          size='small'
          aria-label={t('team.create.effort', { defaultValue: 'Effort' })}
          placeholder={t('team.create.effortDefault', { defaultValue: 'Default effort' })}
          value={thoughtLevel}
          allowClear
          onChange={(value: string | undefined) => void handleEffortChange(value)}
          options={effortOption.options.map((option) => ({ value: option.value, label: option.label }))}
        />
      )}
      {supportsFast && (
        <Tooltip
          content={
            fast
              ? t('team.create.fastOn', { defaultValue: 'Fast: quicker output, higher usage' })
              : t('team.create.fastOff', { defaultValue: 'Standard speed' })
          }
        >
          <Button
            size='mini'
            aria-pressed={Boolean(fast)}
            aria-label={t('team.create.fast', { defaultValue: 'Fast' })}
            data-testid='team-member-fast-toggle'
            onClick={() => onChange({ fast: !fast })}
            icon={<Lightning theme={fast ? 'filled' : 'outline'} size='12' />}
            className={`!h-24px !rounded-6px !px-6px !text-12px ${
              fast
                ? '!border-[rgb(var(--warning-6))] !bg-[rgba(var(--warning-6),0.14)] !text-t-primary'
                : '!border-border-2 !bg-transparent !text-t-tertiary hover:!text-t-secondary'
            }`}
          >
            {t('team.create.fast', { defaultValue: 'Fast' })}
          </Button>
        </Tooltip>
      )}
    </div>
  );
};

export default TeamMemberRuntimeSelect;
