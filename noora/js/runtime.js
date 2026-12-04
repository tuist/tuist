import {
  PlaceCursorAtEnd,
  NooraNumberStepper,
  NooraFilterValueForm,
  NooraFilterChip,
} from "./hooks.js";
import NooraAvatar from "./Avatar.js";
import NooraChart from "./Chart.js";
import NooraCheckbox from "./Checkbox.js";
import NooraCollapsible from "./Collapsible.js";
import NooraDatePicker from "./DatePicker/index.js";
import NooraDigitInput from "./DigitInput.js";
import NooraDitherWave from "./DitherWave.js";
import NooraDropdown from "./Dropdown.js";
import NooraIconTransition from "./IconTransition.js";
import NooraModal from "./Modal.js";
import NooraPopover from "./Popover.js";
import NooraScrollArea from "./ScrollArea.js";
import NooraSelect from "./Select.js";
// Defines the <noora-spinner> and <noora-button-group-indicator> elements.
import "./Spinner.js";
import "./ButtonGroup.js";
import NooraTable from "./Table.js";
import NooraTabs from "./Tabs.js";
import NooraTagsInput from "./TagsInput.js";
import NooraToggle from "./Toggle.js";
import NooraTooltip from "./Tooltip.js";

const Hooks = {
  PlaceCursorAtEnd,
  NooraAvatar,
  NooraChart,
  NooraCheckbox,
  NooraCollapsible,
  NooraDatePicker,
  NooraDigitInput,
  NooraDitherWave,
  NooraDropdown,
  NooraFilterChip,
  NooraFilterValueForm,
  // The shared menu hook; Noora.Menu uses this name.
  NooraMenu: NooraDropdown,
  NooraIconTransition,
  NooraModal,
  NooraNumberStepper,
  NooraPopover,
  NooraScrollArea,
  NooraSelect,
  NooraTable,
  NooraTabs,
  NooraTagsInput,
  NooraToggle,
  NooraTooltip,
};

export default { Hooks };
