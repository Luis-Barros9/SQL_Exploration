# %%
import matplotlib.pyplot as plt
import numpy as np
import csv
import re

# %% [markdown]
# ### Configuração dos Caminhos dos Ficheiros
# 
# 

# %%
OPTD_CSV_PATH = '../../data/jobBenchmark/stats/optd.csv'
SQL_CSV_PATH = '../../data/jobBenchmark/stats/sqlExploration.csv'

def load_csv(filepath):
    dados = {}
    try:
        with open(filepath, mode='r', encoding='utf-8') as f:
            reader = csv.DictReader(f, delimiter=';')
            for row in reader:
                query_name = row['query']
                dados[query_name] = {
                    'avg': float(row['avg']),
                    'stdev': float(row['stdev'])
                }
    except FileNotFoundError:
        print(f"Erro: O ficheiro {filepath} não foi encontrado.")
        exit(1)
    return dados

# %% [markdown]
# ### Carregar e Preparar Dados

# %%

optd_data = load_csv(OPTD_CSV_PATH)
sql_data = load_csv(SQL_CSV_PATH)

queries = list(optd_data.keys())


# Ordenar as queries pelo número que contêm (ex: q1a, q2a... q10a, q12a), assumir que têm as mesmas    
queries.sort(key=lambda x: int(re.search(r'\d+', x).group()))


optd_means = [optd_data[q]['avg'] for q in queries]
optd_stdevs = [optd_data[q]['stdev'] for q in queries]

sql_means = [sql_data[q]['avg'] for q in queries]
sql_stdevs = [sql_data[q]['stdev'] for q in queries]

sql_all_means = [sql_data["all"]['avg']]
sql_all_stdevs = [sql_data["all"]['stdev']]

# OPTD: Somatório do tempo de todas as queries para simular execução sequencial
optd_all_means = [np.sum(optd_means)]
# raiz quadrada da soma das variâncias (stdev^2)
optd_all_stdevs = [np.sqrt(np.sum(np.square(optd_stdevs)))]

print("optd stdevs:", optd_all_stdevs[0])





# %% [markdown]
# ### Criação do gráfico 1

# %%
x = np.arange(len(queries))  
width = 0.35  # Largura das barras

fig, ax = plt.subplots(figsize=(14, 7))

rects1 = ax.bar(x - width/2, optd_means, width, label='Optd', 
                color='indianred', yerr=optd_stdevs, capsize=4, alpha=0.9)

rects2 = ax.bar(x + width/2, sql_means, width, label='Optimization in SQL', 
                color='steelblue', yerr=sql_stdevs, capsize=4, alpha=0.9)

ax.set_ylabel('Optimization time (ms)', fontsize=12, fontweight='bold')
ax.set_title('Comparison of Optimization Times per Query', fontsize=14, fontweight='bold', pad=20)
ax.set_xticks(x)
ax.set_xticklabels(queries, fontsize=11)
ax.legend(fontsize=11)


ax.yaxis.grid(True, linestyle='--', which='major', color='grey', alpha=.25)


def autolabel(rects):
    """Anexa um texto no fundo de cada barra com o valor da média."""
    for rect in rects:
        height = rect.get_height()
        ax.annotate(f'{height:.1f}',
                    xy=(rect.get_x() + rect.get_width() / 2, 1), # 1 point acima da base
                    xytext=(0, 3),  # 3 points de offset vertical
                    textcoords="offset points",
                    ha='center', va='bottom', fontsize=9, color='white', fontweight='bold', rotation=90)

autolabel(rects1)
autolabel(rects2)


# %%
# Ajustar layout e exibir ou guardar
fig.tight_layout()

# %% [markdown]
# ### Criação do Gráfico 2: Execução Global (Simultâneo vs Sequencial)

# %%
fig2, ax2 = plt.subplots(figsize=(5, 7))

labels = ['Global Execution']
x2 = np.arange(len(labels))
width2 = 0.25

rects_all_1 = ax2.bar(x2 - width2/2, optd_all_means, width2, label='Optd (Sequential Sum)', 
                      color='indianred', yerr=optd_all_stdevs, capsize=6, alpha=0.9)

rects_all_2 = ax2.bar(x2 + width2/2, sql_all_means, width2, label='Optimization in SQL (Simultaneous)', 
                      color='steelblue', yerr=sql_all_stdevs, capsize=6, alpha=0.9)

ax2.set_ylabel('Total Optimization Time (ms)', fontsize=12, fontweight='bold')
ax2.set_title('Total Execution: Sequential vs Simultaneous', fontsize=14, fontweight='bold', pad=20)
ax2.set_xticks(x2)
ax2.set_xticklabels(labels, fontsize=12, fontweight='bold')
ax2.legend(fontsize=11)

# 2. ADICIONAR PADDING LATERAL 
# Como a posição x2 é 0, definir os limites entre -0.6 e 0.6 cria espaço vazio à esquerda e direita
ax2.set_xlim(-0.6, 0.6)

ax2.yaxis.grid(True, linestyle='--', which='major', color='grey', alpha=.25)

def autolabel_horizontal(ax, rects):
    for rect in rects:
        height = rect.get_height()
        ax.annotate(f'{height:.1f}',
                    xy=(rect.get_x() + rect.get_width() / 2, height / 2),
                    xytext=(0, 0),
                    textcoords="offset points",
                    ha='center', va='center', fontsize=11, color='white', fontweight='bold')

autolabel_horizontal(ax2, rects_all_1)
autolabel_horizontal(ax2, rects_all_2)

fig2.tight_layout()

# %%
# Exibir ambos os gráficos (ou guardar)
# plt.savefig('comparacao_individual.png', dpi=300, bbox_inches='tight')
# fig2.savefig('comparacao_global.png', dpi=300, bbox_inches='tight')

plt.show()


