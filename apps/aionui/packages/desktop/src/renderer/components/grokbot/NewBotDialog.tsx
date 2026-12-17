/**
 * @license
 * Copyright 2025 AionUi (aionui.com)
 * SPDX-License-Identifier: Apache-2.0
 */

import React, { useState } from 'react';
import { useTranslation } from 'react-i18next';
import { Input, Modal, Select } from '@arco-design/web-react';
import { grokbotApi } from '@renderer/pages/grokbot/api';
import { useGrokBotRoster } from '@renderer/pages/grokbot/logic/useGrokBot';

interface NewBotDialogProps {
  onClose: () => void;
  onCreated: (agentId: string) => void;
}

/**
 * Create a bot through Grok Bot's own dialog.
 *
 * Creation happens by driving the real app (the host clicks "New Bot", types the
 * name, and confirms), so a failure here usually means Grok Bot is not running
 * rather than bad input — surface the host's message verbatim.
 */
const NewBotDialog: React.FC<NewBotDialogProps> = ({ onClose, onCreated }) => {
  const { t } = useTranslation();
  const { data: roster } = useGrokBotRoster();
  const [name, setName] = useState('');
  const [sectionId, setSectionId] = useState<string | undefined>(undefined);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const sections = roster?.sections ?? [];

  const handleCreate = async () => {
    const trimmed = name.trim();
    if (!trimmed || busy) return;
    setBusy(true);
    setError(null);
    try {
      const result = await grokbotApi.create.invoke({ name: trimmed, sectionId });
      onCreated(result.agent.id);
      onClose();
    } catch (err) {
      setError(err instanceof Error ? err.message : String(err));
    } finally {
      setBusy(false);
    }
  };

  return (
    <Modal
      title={t('grokbot.newBot.title')}
      visible
      autoFocus
      confirmLoading={busy}
      okText={t('grokbot.newBot.create')}
      cancelText={t('grokbot.newBot.cancel')}
      onOk={() => void handleCreate()}
      onCancel={onClose}
      unmountOnExit
    >
      <Input
        value={name}
        onChange={setName}
        placeholder={t('grokbot.newBot.placeholder')}
        aria-label={t('grokbot.newBot.nameLabel')}
        onPressEnter={() => void handleCreate()}
      />
      {sections.length > 1 && (
        <Select
          className='mt-10px w-full'
          placeholder={t('grokbot.newBot.sectionLabel')}
          value={sectionId}
          onChange={(value) => setSectionId(value as string)}
          allowClear
        >
          {sections.map((section) => (
            <Select.Option key={section.id} value={section.id}>
              {section.name}
            </Select.Option>
          ))}
        </Select>
      )}
      {error && <div className='mt-8px text-12px text-red-500'>{error}</div>}
    </Modal>
  );
};

export default NewBotDialog;
