import { Right } from '@icon-park/react';
import classNames from 'classnames';
import React from 'react';
import { useTranslation } from 'react-i18next';
import { getShortcutsService } from '@/renderer/utils/commands/shortcuts/app/service';
import { useSnapshot } from '@/renderer/utils/commands/shortcuts/store';
import {
  findSearchTokenRanges,
  splitSearchText,
  type SearchMatchHint,
  type SearchRange,
} from '@/renderer/utils/commands/palette/paletteSearch';
import type {
  CommandPaletteActionItem,
  CommandPaletteRow,
  CommandPaletteSubmenuItem,
} from '@/renderer/utils/commands/palette/paletteLogic';
import ShortcutKeys from '@/renderer/components/commands/ShortcutsReference/ShortcutKeys';
import css from './CommandPalette.module.css';

/**
 * Row rendering ported from t3code's `CommandPaletteResults.tsx` and `ThreadSearchMatch.tsx`
 * (MIT, © 2026 T3 Tools Inc., commit `dc7270581800518b9d7d4db6c8e13852067c8c2d`), rebuilt on Arco/CSS Modules.
 */

/** `text` with each range emphasized. */
const HighlightedSearchText: React.FC<{ text: string; ranges: ReadonlyArray<SearchRange> }> = ({ text, ranges }) => {
  if (ranges.length === 0) return <>{text}</>;
  return (
    <>
      {splitSearchText(text, ranges).map((part) =>
        part.highlighted ? (
          <mark className={css.mark} key={part.start}>
            {part.text}
          </mark>
        ) : (
          <React.Fragment key={part.start}>{part.text}</React.Fragment>
        )
      )}
    </>
  );
};

/** Why a row matched when its title does not show it: the field and its match. */
const SearchMatchHintLine: React.FC<{ hint: SearchMatchHint }> = ({ hint }) => (
  <span className={css.hintLine}>
    <span className={css.hintLabel}>{hint.label}:</span> <HighlightedSearchText text={hint.text} ranges={hint.ranges} />
  </span>
);

const MessageExcerpt: React.FC<{ snippet: string; query: string }> = ({ snippet, query }) => (
  <span className={css.hintLine}>
    <HighlightedSearchText text={snippet} ranges={findSearchTokenRanges(snippet, query)} />
  </span>
);

const ResultRow: React.FC<{
  item: CommandPaletteActionItem | CommandPaletteSubmenuItem;
  active: boolean;
  onExecute: (item: CommandPaletteActionItem | CommandPaletteSubmenuItem) => void;
  onHover: (value: string) => void;
}> = ({ item, active, onExecute, onHover }) => {
  const registry = getShortcutsService().registry;
  const catalog = useSnapshot(registry.catalog);
  const keys = item.shortcutCommand ? catalog.find((row) => row.id === item.shortcutCommand)?.keys : undefined;
  const match = item.threadContentMatch;
  return (
    <div
      id={`palette-item-${item.value}`}
      role='option'
      aria-selected={active}
      aria-disabled={item.disabled}
      data-palette-value={item.value}
      className={classNames(css.row, active && css.rowActive, item.disabled && css.rowDisabled)}
      onMouseMove={() => onHover(item.value)}
      onClick={() => {
        if (!item.disabled) onExecute(item);
      }}
    >
      <span className={css.rowIcon}>{item.icon}</span>
      <span className={css.rowBody}>
        <span className={css.rowTitle}>
          {item.titleLeadingContent}
          <span className={css.rowTitleText}>{item.title}</span>
          {item.titleTrailingContent}
        </span>
        {match ? (
          <MessageExcerpt snippet={match.snippet} query={match.query} />
        ) : item.matchHint ? (
          <SearchMatchHintLine hint={item.matchHint} />
        ) : item.description ? (
          <span className={css.hintLine}>{item.description}</span>
        ) : null}
      </span>
      {keys && keys.length > 0 && <ShortcutKeys keys={keys} className={css.rowKeys} />}
      {item.timestamp && !keys?.length && <span className={css.rowTime}>{item.timestamp}</span>}
      {item.kind === 'submenu' && <Right theme='outline' size={14} className={css.rowChevron} />}
    </div>
  );
};

export const PaletteResults: React.FC<{
  rows: ReadonlyArray<CommandPaletteRow>;
  highlighted: string | null;
  emptyMessage: string;
  onExecute: (item: CommandPaletteActionItem | CommandPaletteSubmenuItem) => void;
  onHover: (value: string) => void;
}> = ({ rows, highlighted, emptyMessage, onExecute, onHover }) => {
  const { t } = useTranslation();
  if (rows.length === 0) {
    return (
      <div className={css.empty} role='status'>
        {emptyMessage}
      </div>
    );
  }
  return (
    <div role='listbox' aria-label={t('palette.results')} className={css.list}>
      {rows.map((row) =>
        row.kind === 'label' ? (
          <div
            key={row.key}
            className={classNames(css.groupLabel, row.first && css.groupLabelFirst)}
            role='presentation'
          >
            {row.label}
          </div>
        ) : (
          <ResultRow
            key={row.key}
            item={row.item}
            active={highlighted === row.item.value}
            onExecute={onExecute}
            onHover={onHover}
          />
        )
      )}
    </div>
  );
};
