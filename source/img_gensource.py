import sys

# print the spliced version of a file
def splice_file(filepath):
    sections = {"start": []}
    active_section = "start"
    sections[active_section].append(f";&&{filepath}@@{active_section}\n")
    with open(filepath, "r") as file:
        for line in file:
            stripped = line.strip()
            if stripped.startswith(";##"):
                flpth = stripped[3:].split("@@")[0]
                sect = stripped[3:].split("@@")[1]
                sections[active_section].extend(splice_file(flpth)[sect])
            elif stripped.startswith(";@@"):
                sections[active_section].append(f";!!{filepath}@@{active_section}\n")
                active_section = stripped[3:]
                sections[active_section] = [f";&&{filepath}@@{active_section}\n"]
            else:
                sections[active_section].append(line)
    sections[active_section].append(f";!!{filepath}@@{active_section}\n")
    return sections

if len(sys.argv) != 2:
    print("Expected one argument...")
    sys.exit()

sections = splice_file(sys.argv[1])
for section in sections.values():
    for line in section:
        print(line, end="")
