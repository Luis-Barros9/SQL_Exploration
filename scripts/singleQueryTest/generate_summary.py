import os
import re
import argparse
import statistics
from pathlib import Path

def generate_summary(directory_path):
    target_dir = Path(directory_path)

    if not target_dir.exists() or not target_dir.is_dir():
        print(f"Erro: O diretório '{directory_path}' não foi encontrado.")
        return

    # Expressão regular para apanhar exatamente o formato do PostgreSQL
    time_pattern = re.compile(r"total_time_seconds\s*\n-+\s*\n\s*([0-9]+\.[0-9]+)")

    results = {}

    # 1. Processar ficheiros individuais das queries
    for filepath in target_dir.glob("q*a_memo.sql.txt"):
        query_name = filepath.name.split('_')[0]
        
        with open(filepath, 'r', encoding='utf-8') as f:
            content = f.read()
            
        matches = time_pattern.findall(content)
        times = [float(match) for match in matches]

        if times:
            results[query_name] = times

    # 2. Processar o ficheiro de execução simultânea (all.txt)
    all_txt_path = target_dir / "all.txt"
    all_times = []
    if all_txt_path.exists():
        with open(all_txt_path, 'r', encoding='utf-8') as f:
            content = f.read()
        matches = time_pattern.findall(content)
        all_times = [float(match) for match in matches]

    if not results and not all_times:
        print(f"Não foram encontrados tempos válidos nos ficheiros em {directory_path}.")
        return

    # Dicionário extra para guardar as médias de cada query individual
    query_means = {}
    
    summary_path = target_dir / "summary.txt"
    
    with open(summary_path, 'w', encoding='utf-8') as f:
        # --- SECÇÃO 1: Estatísticas por Query Individual ---
        if results:
            header = f"{'Query':<10} | {'Count':<7} | {'Min (s)':<10} | {'Max (s)':<10} | {'Média (s)':<10} | {'Desvio Pad (s)':<10}"
            f.write("-" * 75 + "\n")
            f.write(header + "\n")
            f.write("-" * 75 + "\n")

            for query in sorted(results.keys()):
                times = results[query]
                count = len(times)
                
                t_min = min(times)
                t_max = max(times)
                t_mean = statistics.mean(times)
                t_std = statistics.stdev(times) if count > 1 else 0.0

                # Guardar a média para usar nas estatísticas globais
                query_means[query] = t_mean

                row = f"{query:<10} | {count:<7} | {t_min:<10.6f} | {t_max:<10.6f} | {t_mean:<10.6f} | {t_std:<10.6f}"
                f.write(row + "\n")
                
            # --- SECÇÃO 2: Estatísticas Globais (Apenas das queries individuais) ---
            f.write("\n" + "-" * 75 + "\n")
            f.write("ESTATÍSTICAS GLOBAIS (Baseadas nas médias das queries individuais)\n")
            f.write("=" * 75 + "\n")
            
            all_means = list(query_means.values())
            
            if all_means:
                global_mean = statistics.mean(all_means)
                global_stdev = statistics.stdev(all_means) if len(all_means) > 1 else 0.0
                
                max_query = max(query_means, key=query_means.get)
                min_query = min(query_means, key=query_means.get)
                
                f.write(f"{'Média Global de todas as Queries:':<35} {global_mean:.6f} s\n")
                f.write(f"{'Desvio Padrão das Médias:':<35} {global_stdev:.6f} s\n")
                f.write(f"{'Query com MAIOR média:':<35} {max_query} ({query_means[max_query]:.6f} s)\n")
                f.write(f"{'Query com MENOR média:':<35} {min_query} ({query_means[min_query]:.6f} s)\n")

        # --- SECÇÃO 3: Estatísticas da Execução Simultânea (all.txt) ---
        if all_times:
            count = len(all_times)
            t_min = min(all_times)
            t_max = max(all_times)
            t_mean = statistics.mean(all_times)
            t_std = statistics.stdev(all_times) if count > 1 else 0.0

            f.write("\n" + "-" * 75 + "\n")
            f.write("ESTATÍSTICAS DA EXECUÇÃO SIMULTÂNEA (all.txt)\n")
            f.write("=" * 75 + "\n")
            f.write(f"{'Contagem de Execuções:':<35} {count}\n")
            f.write(f"{'Tempo Mínimo:':<35} {t_min:.6f} s\n")
            f.write(f"{'Tempo Máximo:':<35} {t_max:.6f} s\n")
            f.write(f"{'Tempo Médio:':<35} {t_mean:.6f} s\n")
            f.write(f"{'Desvio Padrão:':<35} {t_std:.6f} s\n")
            
    print(f"Sucesso! Sumário estatístico gerado em: {summary_path}")

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Gera estatísticas de tempo a partir de logs do PostgreSQL.")
    default_path = "./outputs/job/singleQueryTests"
    
    parser.add_argument(
        "-p", "--path", 
        type=str, 
        default=default_path,
        help=f"Caminho para a pasta com os ficheiros de log (predefinição: {default_path})"
    )
    
    args = parser.parse_args()
    generate_summary(args.path)