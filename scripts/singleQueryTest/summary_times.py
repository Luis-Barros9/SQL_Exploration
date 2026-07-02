import re

planning_pattern = re.compile(r"Planning Time:\s*([0-9.]+)\s*ms")
execution_pattern = re.compile(r"Execution Time:\s*([0-9.]+)\s*ms")

# Lê o teu ficheiro backup_exploration.sql
with open('backup_exploration.sql', 'r', encoding='utf-8') as f:
    sql_content = f.read()

# Divide e executa um a um
comandos = [cmd.strip() for cmd in sql_content.split(';') if cmd.strip()]

for comando in comandos:
    cursor.execute(comando)
    
    # 1. Apanhar outputs diretos dos INSERTs
    if cursor.description is not None:
        for linha in cursor.fetchall():
            texto = linha[0]
            match_plan = planning_pattern.search(texto)
            if match_plan:
                print(f"[{comando[:30]}...] -> Planning Time: {match_plan.group(1)} ms")
                
    # 2. Apanhar outputs dos RAISE NOTICE (vêm da Procedure CALL)
    while conn.notices:
        notice = conn.notices.pop(0) # Remove e lê o notice
        if 'PLAN_OUTPUT:' in notice:
            match_plan = planning_pattern.search(notice)
            if match_plan:
                print(f"[Cost Model Procedure] -> Planning Time: {match_plan.group(1)} ms")