import sys

# print the spliced version of a file
def splice_file(filepath):
    sections = {"start": []}
    active_section = "start"
    with open(filepath, "r") as file:
        for line in file:
            stripped = line.strip()
            if stripped.startswith(";##"):
                flpth = stripped[2:].split("@@")[0]
                sect = stripped[2:].split("@@")[1]
                sections.setdefault(sect, []).extend(splice_file(flpth)[sect])
            elif stripped.startswith(";@@"):
                sections[active_section].append(f";<<<{active_section}<<<")
                active_section = stripped[2:]
                sections[active_section] = [f";>>>{active_section}>>>"]
            else:
                sections[active_section].append(line)
    sections[active_section].append(f";<<<{active_section}<<<")
    return sections

if len(sys.argv) != 2:
    print("Expected one argument...")
    sys.exit()

sections = splice_file(sys.argv[1])
for section in sections.values():
    for line in section:
        print(line, end="")
